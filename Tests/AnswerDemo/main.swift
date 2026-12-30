// AnswerDemo — AI 回答卡片 / Agent 对话卡片（中间一列 + 卡片夹）演示与自检（约 4 分半）
// 卡片栏照应用现在的样子（卡片夹：清单「计划 / 现状 / 已完成」+ 阅读区里正读的一张）测。以前那种排法（摊成一列、摞、一摞要拍板的，应用里走不到了）
//   还留着的几段用 oldRail 打开，结果前面写【旧排法】，结尾报一共几条；那份代码删掉时把它们一起删：
//   2b 栏头 / 摞起 / 收起 / 摊开两列；3a 边做边报里滚动、底边那条、摞里翻、收成一行；3b 一摞（稍后、待发、撤销、并成一批）；
//   指针停在卡上算在操作；「还有 N 张留在上一轮」那一行；重放后的先后；3c 画布在摞里和两列里；6r 一摞的头、翻页、标题那行收起 / 展开。
// 简单卡片：流式渲染 Markdown → 完成 → 钉住 → 第二张卡失败 → 卡内/卡外点击 → 未钉住卡被复用 → 长答案触底放上方并可滚动 → 关闭；
//          卡片上不写 AI 名称。
// Agent 卡片（脚本扮演 Agent）：打开 → 运行中（■、点别处不收起）→ 工具 / 思考 → 正文 + tapkite 块一小段一小段流进来
//   （plan、选项卡、日历结果卡、带主按钮的草稿卡、一张又撤回的卡、一条 status）→ 结论里没有围栏 / JSON；卡片夹在离手指远的那边、
//   顶上和问题胶囊对齐、清单先后对（等你拍板的在前、结果卡在后、撤回的在「已完成」）；按结果卡的「打开」不算用过；按选项卡的按钮（无障碍）
//   → 马上另开一轮、onCardAction 收到隐藏消息、标「在办」、回报了挪到「已完成」并改写那一行；权限 → 清单顶上的确认卡 → 「允许一次」→ completion 收到 id；
//   插话一行和回复；长按卡片（全屏层转来的）→ 卡片下面开标注输入框、边打边记、输入胶囊列出标注了哪张、回车记下、再开一条 Esc 拿掉 →
//   拖底边改高度上限（顶边不动、最矮 220、记下、双击回到默认）；接着问 → 标注接在这句后面、新一轮「往前 N 轮」、账本和【卡片标注】前缀交到调用方；
//   ■ 停止；修改这句；钉住 / 关闭；只在空闲且没钉住时点别处收起；看得见的字里没有「Claude Code」「Codex」；块之间的缝不算卡片。
// 卡片栏（第三张 Agent 卡片，旧排法一遍、卡片夹一遍；清单先后、第一张等你拍板的自己点开、点击穿透、找不到了、跨轮带卡两边都查）：6 张卡 → 栏头「卡片 6 · ● 2 件等你」、结果卡自动摞起（扇形露边角、‹ › / 小圆点翻页）、
//   决策卡不摞；「收起」= 结果卡一行行、点一行只开那一张；「摊开」= 往里扩成两列（外沿不动、中间一列让出 348pt），
//   「收成一摞」收回原处，两列时拖过就不回；块外 1pt 的点：不算卡片、窗口内容完全透明、没有图层阴影（阴影由窗口服务器画）；
//   「打开」的文件不在了 → 「找不到了」（画卡片时、按下时各查一次）；接着问 → 带上没拍的决策卡和结果卡（同一个状态对象、
//   标「上一轮」），新一轮同 id / 同标题的换成新的，带过来的卡上按钮照样交回 Agent，账本里有它们；用过的留在上一轮。
// TapKite 自己办的按钮（第五张之后那张）：后台整理那样的清单，点「不用了」→ 那一行了结（结果 +「撤销」、按钮拿掉、卡不收走）→ 撤销 → 再点 →
//   「接着办」没办成写原因 → 同一份记录在别处（AICardSet）点了，卡片当场跟上 → 存下来另开一张按记录放回：还是了结的样子、再点不再办。
// 纯逻辑：卡片栏放哪边、边缘虚化、「打开」白名单（网址 / mailto / message / 文件 / 「应用程序」里的应用；tapkite:// 归 TapKite 自己办；脚本和可执行文件只在访达里显示）、
//   跨轮带卡（最多 8 张、决策卡优先、权限确认卡和用过的不带）、改了啥（按显示的字段比）、蓝点规则、账本里挂着的新版 / 没看过就撤回。
// 边做边报（第四张 Agent 卡片，卡片放低、卡片栏能滚；旧排法一遍，卡片夹一遍：「新 / 有新版 / 第几版 / 在办」、正读着的不在眼前换、撤回的都留着）：plan 4 件都是「还没做」→ 工具前说的话进过程（灰字 + 每一步），结论空着 →
//   新到的卡带蓝点、计划小块 ✓ + 蓝点 → 真的鼠标点一下 = 看过 → 插话的回复不当结论、灰字不重复 → 隔 1.5 秒一阵 6 张只滚一次、
//   只是摆在眼前不算看过 → 看过的滚在外面更新：底边「更新了 1 张」、点了滚过去亮一下、「改了啥」旧值划掉 → 右下角翻回第 1 版（只读、回到最新）→ 摞起：新到的结果卡在最上面、
//   看过的摞在下面更新 → 底边一条、点了翻过去 → 滚动事件：滑到的算看过，程序滚的不算 → 没看过不在眼前的悄悄换 → 点计划小块跳过去 →
//   没看过但正露在眼前：亮一下、还是没看过 → 指针停在上面：「有更新 · 换上」、按旧版按钮先换上再按一次、点「换上」、选项收起后自动换 →
//   拍过板的更新：已过时 + 更正卡（计划小块跟着它）→ 真的鼠标点没看过的卡上的按钮不丢 → 撤回四种（看过 / 露在眼前 / 不在眼前直接拿掉 /
//   正在看的「收起」/ 拍过板的已过时）→ 滑过 3 秒内新到：「新到 1 条」、自己滚到收起、点了滚过去 → 收成一行的更新：点了展开 →
//   没办成：计划小块琥珀 ! → 结论只要最后一次工具调用之后的 → 账本。另一张：收尾时工具后面没字，整段当结论。
// 一摞（第五张，时间调短，旧排法；卡片夹里另走一遍：拍一件马上交一件，拍完自己换到下一张等你的）：在跑时决策卡照常一张张出来 → 这一轮结束、3 张要你拍板 → 叠成一摞（确认类在前、后面露边角、
//   「要你拍板 1 / 3」+ 小圆点、栏头 3 件等你）→「稍后」放到最后 → 摊开 / 叠回 → 拍板：0.3 秒后翻走、「处理过」里一行「待发」+
//   倒计时圈 +「撤销」、过程块「1 件拍好了」→ 撤销回到最上面、什么都没发 → 连着拍两张并成一批（计时重来、从第一件算有上限）、
//   只剩一张照常展开 → 到点一条隐藏消息带两件、「后台在做 2 件」→ 回报 ✓；另一件没成功 → 自动重试 3 次（「做了吗？」、
//   这一轮结束没回报也算）→ 琥珀「重试」「改一下」、「有 1 件没成功」→「改一下」开标注输入框（卡不在栏里：单独排着）→ 晚到的回报变 ✓ →
//   最后一张也先待发、单件照单条格式交出去 → 都处理完了、点 ✓ 那行看原卡、账本。
// 单张卡（第六张）：指针停在卡上只在最近动过、指针没被触摸藏起来时算在操作 → 先后点两张、过程块写最近按的 → 没成功：按钮照样转圈、
//   「… 秒后自动重试」、卡片拿回来 → 3 次都不行：琥珀「重试」+「改一下」、标题换成还在办的那件、没成功的不算「等你拍板」→
//   晚到的回报：挪到「已完成」→ 这一轮结束没回报也自动重试 →「重试」先问做了没有 → 办好了。
// 视图卡（第八张，最后跑：画布自检要等沙盒，按条件等）：积木流进清单；正读着的画布一到先自检（进度、结论不等；没点开的等点开再查）→ 出图；同一次回复的第 2 张画布只显示 alt；
//   画布里点没声明的 → 拦下 + 一行小字；飞走的静态图里有画布；点「用这条」= 点按钮（同一条隐藏消息、等回报、挪到「已完成」）；账本「一次最多 1 张画布」；
//   第二轮：没过 → 【画布自检】隐藏消息（不进自动重试）→ 改好的换上 → 出图、结论不被「改好了」顶掉；换读另一张时停掉网页进程、再点开重新载入不重查；
//   正读着时来了新版 → 先离屏查、旧的不动 →「有更新 · 换上」→ 换上不重查；新版没过照样交回改、旧的留着；
//   ⤢ 放大（Esc / 再点 ⤢ / 点外面收起）；第三轮：两轮都不行 →「图没画成 · 再画一次」→ 重画的从头查 → 出图；关卡片停掉所有画布。
// 1 分钟规则 / 右上角（4a，最后跑；时间拨快：AgentShelf.now 加偏移，1 分钟 / 10 分钟 / 30 分钟都按真的值算）：1 分钟内答完留在原处、点别处关闭、进「最近」→
//   在跑满 1 分钟（快到点有倒计时线、滚一下从头算）收到右上角：在跑的是圆点（主题 + 实时的这一步，停上去才展开）、彩虹环 → 在跑时点别处立刻收 → 两个都在跑：新的在右边 →
//   在后台做完：精简卡（输入胶囊和完整回答都在、清单里卡都在、不抢焦点、点别处不消失、卡片栏在左边、圆点让到左边）→
//   真的鼠标点一下变完整卡 → 钉住的不收 → 另一个做完了：圆点闪琥珀、不顶掉 →「下一个等你的」→ 换 → 展开后 1 分钟收回 → 精简卡 1 分钟没理：琥珀胶囊（减弱动态效果：常亮）→
//   点它展开、原窗口亮一下 → 钉住的手边卡不收、「–」收到右上角 → 胶囊拖出来（全屏层转来的拖动）= 钉住的独立卡 → 顶栏拖回虚线框 = 收回、取消钉住 →
//   往右划（触摸 / 鼠标）：在跑的停止并移除 → 6 个：打头的 + 4 圆点 +「+1」→ 任务面板（停止 / 关闭 /「最近」）→ 长按胶囊（触摸 / 鼠标）= 任务面板 →
//   顺序（琥珀先到先排 → 在跑新的在前 → 做完看过的）→ 开新对话：有内容的收到右上角、空的关掉 → 10 分钟变淡（没看过 / 在跑 / 主会话不变）、碰一下恢复 →
//   30 分钟归档（主会话 / 等你拍板 / 没看过 / 在跑不归档）、几个一起只提示一次 → 放回 / 重新打开 → 设置 0 = 从不 → 点别处：没拍的板 / 等你确认 / 交回在办 / 主会话
//   收到右上角，什么都没了才关闭 → 原窗口位置拿不到照样展开 → 钉住的永不归档 → 做完看过的只留图标（打头的也是）、圆点上有 activeAlways 跟踪区 →
//   指针停上去：意图延时内不动，之后往左一帧帧展开成带字的胶囊（右边不动、旁边的让开、半路不叠、绿勾淡掉），全屏层转来的触摸按展开后的位置找 →
//   挪到旁边那个：一次换过去（最左边的不挪、指针一直在新展开的那个上）→ 挪开：宽限内还展开着、之后收回原位 → 划过去不展开 → 在跑的也是圆点、
//   停在等你的带字的胶囊上不变 → 展开着的按住（全屏层）= 任务面板、点 = 展开完整卡 → 减弱动态效果：直接到、不滑。前面几张卡测卡片本身，规则先关着（shelf.enabled = false）。
// 主会话的锚 / 接着问（4b，最后跑）：问题胶囊右端锚 / 钉 / 关三个独立圆钮（顺序、间距、36pt、无障碍）→ 点锚锁定（白底、「取消主会话」、提示一句）→
//   开新对话：主会话收到右上角、胶囊上「主」→ 锁另一个就换过去 → 主会话做完了「关闭」= 解除、「最近」带记录 id → 收着的拿到手边（长按处附近）→
//   接进来一句：过程块第一行「拿不准 · 先接着问 · 带上了 Numbers「Q4 预算」的内容」+「改成新对话」（回调给调用方）→ dropRounds 回到检查点
//   （结论、问题胶囊、卡片栏、往前 N 轮都回去，那一轮的权限作废，首问那轮去不掉）→ 归档的、右上角展开着的也拿到手边（手边那张让位）→ 已经在手边的不挪。
// 插入到发起时的输入框（5b，最后跑；插入用假的 onInsert 代替 Coordinator 接的 VoiceTyping）：草稿卡在输入框上问的主按钮「插入到 Mail」+「复制」
//   （TapKite 自己加，Agent 没写；草稿卡不是决策卡）→ 换语气后插入：插的是选中语气那段、转圈「插入中…」→「✓ 已插入到 Mail」+「撤销」、账本里「点了插入到 Mail」→
//   撤销（恢复）→ 撤销没成：琥珀「重试」→ 原来的输入框不在了：「已插入到 Mail 现在的输入框」→ 都找不到：复制 +「已复制，没找到能插入的地方」、一会儿恢复 →
//   输入胶囊里打「插进去吧。」= 按插入、不发给 Agent，「再短一点」照常发 → 换了发起的输入框：按钮跟着改名 → 不在输入框上问的：主按钮「复制」、复制的是选中语气 →
//   写作类要求、没有草稿卡：结论行「插入到 Mail」→ 插进去 / 撤销；不是写作类、有草稿卡的没有 →「接着问 · 带上了 …」长窗口标题折成 2 行 →
//   减弱动态效果：问题胶囊图标的流光停住、恢复又转；纯逻辑：AgentInsertFlow 的先后和兜底（原输入框 → 现在聚焦的 → 没找到；撤销写回 / ⌘Z）、
//   AICard.withInsertActions、写作类要求和「插进去」的说法。
// 真的鼠标 / 键盘（6r，最后跑；不走无障碍）：清单 + 点开的卡 + 输入胶囊里每个看得见的能点的控件 hitTest 都点得到 → 真的点锚 / 钉 → 真的点进输入框、
//   打「ab」回车 → 按住输入框 = 按住说话 → 真的点清单里一行换读、再点收起 →「忽略」（马上走、什么都不发、「你关掉的」里「忽略了」、换到下一张等你的）→
//   「还没做」能按的都按完了 = 拍过板（不再算等你、挪到「已完成」）→ 点开另一个选项：底色长高变矮、内容淡入、箭头转 → 没用工具的一轮没有过程块、接进来的只剩「接着问 · 带上了 …」一行 →「往前 N 轮」展开 / 点开一轮：高度动、内容淡入 → 账本里的「忽略了」。
// 后台接着办（rd，最后跑；会话和对话记录由脚本扮演的 host 给，driver / 外壳 / 胶囊架 / 飞行是真的）：没开着的从页面上点了按钮 → 右上角直接一个圆点
//   （先藏着、从按钮那块飞过去落地才露出来，起点 / 终点 / 时长）、在转、activity 和通知 → 接上会话：按钮在办、【卡片操作】、新的一轮、不弹出来 →
//   一步一发 → 做完原地展开精简卡；已经开着的（收着 / 在手边在跑 = 插话 / 展开着 / 归档着 = 放回胶囊架不展开）；还在接回时再发不接；
//   接回失败（都接不上 = 出错、找你；新开带前情）；不接的几种；等你确认 = needsUser、自己展开精简卡；减弱动态效果不飞；更正卡重开后还在（含旧记录）。
// ANSWER_DEMO_ONLY=3c 只跑视图卡那张、=4a 只跑 1 分钟规则 / 右上角、=4b 只跑主会话 / 接着问、=5b 只跑插入、=6r 只跑真的鼠标 / 键盘、
// =rd 只跑后台接着办（调试用）。
// 设置环境变量 ANSWER_DEMO_SNAPSHOT_DIR=目录 时，会把卡片内容离屏渲染成 PNG（毛玻璃离屏显示为灰底属正常；画布那块贴它自己的截图，名字带 3c_ 的是视图卡，
// 4a_ 的是右上角：胶囊、圆点 +「+N」、精简卡、琥珀、变淡、任务面板、下一个等你的、拖回的虚线框；
// 4b_ 的是顶上的锚 / 钉 / 关、主会话的胶囊、「接着问 · 带上了 …」那一行、改成新对话之后；
// 5b_ 的是草稿卡的「插入到 Mail」、插进去以后、插到现在聚焦的输入框、复制兜底、不在输入框上问的「复制」、结论行的插入、折成 2 行的「接着问」）。
//
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -framework WebKit -framework MapKit Sources/Core.swift Sources/Answer*.swift Sources/AgentPart*.swift \
//   Sources/AgentRouter.swift Sources/ComposerModel.swift Sources/CarryModel.swift Sources/CarryPreview.swift \
//   Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol*.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvas*.swift \
//   Sources/AICardView*.swift Sources/AgentCardBlocks.swift Sources/AgentQuestionPill.swift Sources/AgentHistoryBlock.swift Sources/AgentProcess*.swift Sources/AgentConclusionBlock.swift Sources/AgentInputCapsule.swift Sources/AgentCapsule*.swift Sources/AgentCardNoteBlock.swift Sources/AgentStickyCollapseBar.swift Sources/AgentRail*.swift Sources/AgentCanvasEnlarge.swift Sources/AgentFolderModel.swift Sources/AgentFolder.swift Sources/AgentCardShell.swift Sources/AgentShelf*.swift Sources/DesignSystem.swift \
//   Sources/RecordConversations.swift Sources/RecordDriveRules.swift Sources/RecordDriver.swift \
//   Tests/AnswerDemo/main.swift -o build/answer-demo && ./build/answer-demo
import Cocoa

// 下面几个定义在 ACPAgentTypes.swift / CursorHider.swift / Coordinator.swift（会牵出整个应用）；演示单独编译时放同名桩（再引入新依赖时在此补桩）
enum AgentToolKind: String { case search, fetch, read, edit, execute, think, other }
enum AgentToolImage {
    case file(String)
    case data(Data, mime: String)
    var key: String { switch self { case .file(let p): return p; case .data(let d, let m): return "\(m):\(d.count)" } }
}
final class FloatingTouchReporter: NSGestureRecognizer {}
enum EventSynth { static func foreignMouseTapOwners() -> [String] { [] }
    static func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton = .left, clickState: Int64 = 1) {} }
/// 指针被触摸藏起来了没有（真的在 CursorHider.swift；这里测试自己设）
enum CursorHider { static var isHidden = false }

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// 设置固定成默认值（不写进偏好设置）；「打开」只记一笔，不真去开
UserDefaults.standard.setVolatileDomain(["aiCardPileThreshold": 3, "aiCardRailSide": "auto", "aiCardColumnWidth": 0], forName: UserDefaults.argumentDomain)
// 应用里卡片栏是卡片夹，这份检查照它跑。以前那种排法（摊成一列、摞、一摞要拍板的；代码还在、应用里走不到）的外观只剩标着【旧排法】的几段在查，
// 用 oldRail 打开；那份代码删掉时这几段一起删
AgentCardShell.usesFolder = true
/// 开一张旧排法的卡（只给标着【旧排法】的几段用）
func oldRail<T>(_ open: () -> T) -> T {
    AgentCardShell.usesFolder = false
    defer { AgentCardShell.usesFolder = true }
    return open()
}
/// 正在跑【旧排法】的那几段；它们查了多少条，最后单独写出来
var inOldRail = false
var oldRailChecks = 0
AgentCardShell.pointerHiddenByTouch = { CursorHider.isHidden }   // 应用里由 AppWiring 接上
var opened: [AgentCardShell.OpenTarget] = []
// tapkite:// 照样交给 AICardLinks（下面登记了演示用的「接着办」「不用了」「撤销」，不碰后台整理和对话记录），别的只记一笔
AgentCardShell.performOpen = { t, done in
    opened.append(t)
    if case .tapkite(let link) = t { AICardLinks.shared.perform(link, done) } else { done(.navigated) }
}
let demoGone = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!     // 「记录已经不在了」的那份
var demoDismissed: [UUID] = [], demoUndismissed: [UUID] = [], demoOpened: [UUID] = []
AICardLinks.shared.on(AICardProtocol.conversationID) { id, done in
    demoOpened.append(id)
    done(id == demoGone ? .failed("那份对话的记录已经不在了") : .navigated)
}
AICardLinks.shared.on(AICardProtocol.dismissID) { id, done in
    demoDismissed.append(id)
    done(.done(line: "不再提醒", settles: true, undo: AICardProtocol.undismissLink(id)))
}
AICardLinks.shared.on(AICardProtocol.undismissID) { id, done in
    demoUndismissed.append(id)
    done(.done(line: "会再提醒", settles: false, undo: nil))
}
// 右上角的圆点不跟着真的鼠标展开（真的指针正好停在那里也不影响检查；4a 里换成测试自己的指针 pointer4）
AgentShelf.pointer = { nil }
AgentShelf.activePoint = { nil }      // 胶囊架不跟着真的鼠标换屏幕（测试按对话所在的屏幕排）

let panel = AnswerPanel.shared
// 前面几张卡测的是卡片本身：1 分钟规则 / 右上角先关着（照旧：点别处只收起空闲且没钉住的、新卡顶掉旧卡、不计时），最后 4a 那段再打开
panel.shelf.enabled = false
AgentShelf.shelveHintKey = nil        // 收到右上角时的头两次提示：只在 ⑱ 里打开（别的段落数着 noticeLog）
AgentShelf.openListKey = nil          // 开着的对话不记进 defaults
let t0 = Date()
var failures: [String] = []
let snapshotDir = ProcessInfo.processInfo.environment["ANSWER_DEMO_SNAPSHOT_DIR"]

func log(_ s: String) { print(String(format: "[%5.2fs] ", Date().timeIntervalSince(t0)) + s) }
func check(_ ok: Bool, _ what: String) {
    log((ok ? "✓ " : "✗ ") + (inOldRail ? "【旧排法】" : "") + what)
    if inOldRail { oldRailChecks += 1 }
    if !ok { failures.append(what) }
}
/// 锁屏 / 显示器休眠时 WindowServer 不应用窗口移动（普通 NSPanel 同样如此，约 0.2s 后原点被还原），
/// 此时位置类检查只给警告，不计失败
let screenLocked: Bool = {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return CGDisplayIsAsleep(CGMainDisplayID()) != 0 || (session?["CGSSessionScreenIsLocked"] as? Bool ?? false)
}()
/// 锁屏 / 显示器休眠时窗口服务器不给 key：只给警告，不计失败
func keyCheck(_ ok: Bool, _ what: String) {
    if !ok && screenLocked { log("⚠︎ 跳过（锁屏/显示器休眠，窗口当不了 key）：" + what); return }
    check(ok, what)
}
func geomCheck(_ ok: Bool, _ what: String) {
    if !ok && screenLocked { log("⚠︎ 跳过（锁屏/显示器休眠，窗口移动不生效）：" + what); return }
    check(ok, what)
}
/// 要开窗口的那部分从这一刻起算：前面的纯逻辑检查要跑几秒，照 t0 算的话开头那几步会挤在一起、一口气全到点
var stageStart = t0
func at(_ t: TimeInterval, _ block: @escaping () -> Void) {
    let timer = Timer(fire: stageStart.addingTimeInterval(t), interval: 0, repeats: false) { _ in block() }
    timer.tolerance = 0
    RunLoop.main.add(timer, forMode: .common)
}
/// 卡片窗口：层级 1（普通窗口之上、全屏触控层之下）
let cardLevel = NSWindow.Level(rawValue: 1)
func cardWindows() -> [NSWindow] {
    NSApp.windows.filter { $0.isVisible && $0.level == cardLevel && $0.alphaValue > 0.01 }.sorted { $0.windowNumber < $1.windowNumber }
}
func cgFrame(_ w: NSWindow) -> CGRect { ScreenGeometry.toCG(w.frame) }
func allViews(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(allViews) }
/// 看得见的字：自己画的文字、文本框、文本视图、无障碍值 / 标签（不含提示 toolTip）
func visibleTexts(in w: NSWindow) -> [String] {
    guard let root = w.contentView else { return [] }
    return allViews(root).filter { !$0.isHiddenOrHasHiddenAncestor }.flatMap { v -> [String] in
        var out: [String] = []
        if let t = v as? AgentShellText { out.append(t.text.string) }
        if let f = v as? NSTextField { out.append(f.stringValue); out.append(f.placeholderAttributedString?.string ?? f.placeholderString ?? "") }
        if let tv = v as? NSTextView { out.append(tv.string) }
        if let s = v.accessibilityValue() as? String { out.append(s) }
        if let l = v.accessibilityLabel() { out.append(l) }
        return out
    }
}
/// 通过辅助功能接口「按下」卡片上的按钮（与 VoiceOver 走同一路径）
func press(_ label: String, in window: NSWindow) -> Bool {
    func find(_ v: NSView) -> NSView? {
        if !v.isHiddenOrHasHiddenAncestor, v.accessibilityRole() == .button, v.accessibilityLabel() == label { return v }
        for s in v.subviews { if let f = find(s) { return f } }
        return nil
    }
    guard let root = window.contentView, let b = find(root) else { return false }
    return b.accessibilityPerformPress()
}
/// 同上，只在某个视图里找（同一个窗口里好几张卡都有的按钮，比如「上一版」）
func pressIn(_ label: String, _ root: NSView) -> Bool {
    guard let b = allViews(root).first(where: { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityRole() == .button && $0.accessibilityLabel() == label }) else { return false }
    return b.accessibilityPerformPress()
}
func hasButtonIn(_ label: String, _ root: NSView) -> Bool {
    allViews(root).contains { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityRole() == .button && $0.accessibilityLabel() == label }
}
func hasButton(_ label: String, in window: NSWindow) -> Bool {
    guard let root = window.contentView else { return false }
    return allViews(root).contains { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityRole() == .button && $0.accessibilityLabel() == label }
}
// ---- 卡片夹里点来点去：按清单顶上那格、按那一行（和用户走的是同一条路） ----
/// 这张卡现在待在哪（等你拍板 / 现状 / 你拍板的 / 办完的 / 你关掉的 / 撤回的；nil = 清单里没有）
func place(_ id: String, _ sh: AgentCardShell) -> AgentFolderSort.Place? {
    sh.folderItems().first { $0.id == id }.map { AgentFolderSort.place($0.card, $0.state, used: $0.used, permission: $0.permission) }
}
/// 换到某一栏（真的按顶上那格；只有一张卡时没有这三格）
func showTab(_ t: AgentFolderTab, _ sh: AgentCardShell) {
    let f = sh.rail.folder
    if f.list.showsTabs, f.list.tab != t { _ = f.tabView(t)?.accessibilityPerformPress() }
}
/// 清单里某一行（先换到它在的那一栏）
func folderRow(_ id: String, _ sh: AgentCardShell) -> AgentFolderRowView? {
    guard let p = place(id, sh) else { return nil }
    showTab(p == .waiting || p == .now ? .now : .done, sh)
    return sh.rail.folder.rowView(id)
}
/// 这张卡是不是归在「之前几轮」（之前几轮带过来的、留下还能用的）
func isEarlier(_ id: String, _ sh: AgentCardShell) -> Bool? { sh.folderItems().first { $0.id == id }?.earlier }
/// 清单里「现状」那一栏的行，从上到下
func nowRows(_ sh: AgentCardShell) -> [String] { showTab(.now, sh); return sh.rail.folder.rowIDs }
/// 那一行上的小字（「新」「在办」「第 2 版」……）
func marks(_ id: String, _ sh: AgentCardShell) -> [AgentFolderRow.Mark] { folderRow(id, sh)?.row.marks ?? [] }
/// 点那一行，在阅读区里打开这张卡（已经在读的不再点：再点是收起）
@discardableResult func openRow(_ id: String, _ sh: AgentCardShell) -> Bool {
    let row = folderRow(id, sh)
    if sh.rail.folder.readingID != id {
        guard let tap = row.map(allViews)?.first(where: { $0.accessibilityRole() == .button }), tap.accessibilityPerformPress() else { return false }
    }
    return sh.rail.folder.readingID == id && sh.rail.view(for: id)?.superview != nil
}
/// 点开这张卡，再按上面的按钮（无障碍）
func pressOn(_ id: String, _ label: String, _ sh: AgentCardShell) -> Bool { openRow(id, sh) && press(label, in: sh.rail.window) }
func snapshot(_ w: NSWindow, _ name: String) {
    guard let dir = snapshotDir, let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}
if let d = snapshotDir { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }

// ---- 纯逻辑：回答里的 Markdown 表格（真的表格，列宽跟着宽度分，放不下格子里折行，不再折到下一行乱掉） ----
do {
    let fits = AnswerTable.columnWidths(natural: [30, 90, 60], available: 400)
    check(fits == [30, 90, 60], "表格放得下：每列按内容宽，不撑满（\(fits)）")
    let tight = AnswerTable.columnWidths(natural: [26, 98, 1000, 300, 50], available: 600)
    check(tight.reduce(0, +) <= 600, "表格放不下：列宽加起来不超过能用的宽度（\(tight.map { Int($0) })）")
    check(tight[0] == 26 && tight[1] == 98 && tight[4] == 50, "放不下时短的列保持一行（类型 / 对象 / 有效期）")
    check(tight[2] > tight[3] && tight[3] >= AnswerTable.minFlexWidth, "长的列按内容多少分剩下的宽度，最窄 \(Int(AnswerTable.minFlexWidth))")
    let narrow = AnswerTable.columnWidths(natural: [26, 98, 1000, 300, 50], available: 280)
    check(narrow.reduce(0, +) <= 280 + 1, "很窄时保底以后也不超出（\(narrow.map { Int($0) })）")

    let md = """
    | 类型 | 对象 | 值（一段话） | 有效期 |
    |---|---|---|---|
    | 偏好 | 回答语言和长度 | 用中文，先给结论，写短 | 永久 |
    | 项目 | 发布前检查清单 | 评审会上定的 12 项发布前检查，放在 docs/release/checklist.md。先不对外；改完打分规则（覆盖 3 + 风险 3 + 耗时 1）再转成 `checklist.csv` 发给大家。 | 项目结束 |
    | 备注<br>两行 | | 空格子 | |
    """
    let out = AnswerMarkdown.render(md)
    check(out.wide, "带表格的回答可以放宽卡片")
    let flat = AnswerMarkdown.flattened(out.text).components(separatedBy: "\n")
    check(flat.count == 4 && flat[0] == "类型\t对象\t值（一段话）\t有效期", "插回去的纯文字：表格一行还是一行、格子用制表符隔开（\(flat.first ?? "")）")
    check(flat.count == 4 && flat[2].contains("checklist.csv") && !flat[2].contains("`"), "行内记号去掉了")
    check(flat.count == 4 && flat[3].hasPrefix("备注 两行\t"), "格子里的 <br> 插回去是空格")
    check(out.plain.components(separatedBy: "\n").count == 4, "复制的纯文本一行一行（不是一格一行）")
    let view = AgentAnswerView()
    view.setText(out.text)
    let hWide = view.measure(width: 700), hNarrow = view.measure(width: 360), hAgain = view.measure(width: 700)
    check(hNarrow > hWide, "窄的时候格子里折行，表格变高（700 宽 \(Int(hWide))，360 宽 \(Int(hNarrow))）")
    check(abs(hAgain - hWide) < 1, "宽度换回来高度也回来（列宽每次按当时的宽度重新分）")
}

// ---- 纯逻辑：卡片栏放哪边（照审阅页 railFit）、滚动区边缘虚化 ----
do {
    let v = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    var f = AgentRail.fit(visible: v, left: 600, column: 360, fingerX: 700, sticky: nil, setting: "auto", shift: true)
    check(f.side == .right && f.left == 600, "手指在中间一列左半边 → 卡片栏放右边")
    f = AgentRail.fit(visible: v, left: 600, column: 360, fingerX: 900, sticky: nil, setting: "auto", shift: true)
    check(f.side == .left && f.left == 600, "手指在右半边 → 放左边")
    f = AgentRail.fit(visible: v, left: 300, column: 360, fingerX: 600, sticky: nil, setting: "auto", shift: true)
    check(f.side == .left && f.left == 402, "左边放不下：整张卡往里挪（≤140pt）→ 402")
    f = AgentRail.fit(visible: v, left: 300, column: 360, fingerX: 600, sticky: nil, setting: "auto", shift: false)
    check(f.side == .right && f.left == 300, "拖过的卡不挪：换到另一边")
    f = AgentRail.fit(visible: v, left: 100, column: 360, fingerX: 400, sticky: nil, setting: "auto", shift: true)
    check(f.side == .right && f.left == 100, "要挪太多（>140pt）：换边")
    f = AgentRail.fit(visible: v, left: 600, column: 360, fingerX: 900, sticky: nil, setting: "right", shift: true)
    check(f.side == .right, "设置固定在右边")
    f = AgentRail.fit(visible: v, left: 600, column: 360, fingerX: 700, sticky: .left, setting: "auto", shift: true)
    check(f.side == .left, "放过一次就记住那边（放得下就不换）")

    let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 428, height: 250))
    let doc = AgentShellFlipped(frame: NSRect(x: 0, y: 0, width: 428, height: 700))
    sv.documentView = doc
    let blocks = (0..<4).map { i -> AIGlassBlock in
        let b = AIGlassBlock()
        b.frame = NSRect(x: 24, y: 16 + CGFloat(i) * 160, width: 380, height: 150)
        doc.addSubview(b)
        return b
    }
    AgentRail.applyFades(blocks, in: sv, padTop: 16, padBottom: 34)
    check(blocks[0].fade == nil && blocks[1].fade?.topLen == 0 && blocks[1].fade?.bottomLen == 34, "滚动区在顶上：整块看得见的不虚化，压在底边的只有底边渐隐")
    sv.contentView.scroll(to: NSPoint(x: 0, y: 200))
    AgentRail.applyFades(blocks, in: sv, padTop: 16, padBottom: 34)
    check(blocks.contains { $0.fade?.topLen == 18 } && blocks.contains { $0.fade?.bottomLen == 34 }, "滚到中间：上下都渐隐")
    doc.frame.size.height = 240
    AgentRail.applyFades(blocks, in: sv, padTop: 16, padBottom: 34)
    check(blocks.allSatisfy { $0.fade == nil }, "放得下（不滚）：不虚化")
    blocks[0].fade = AIBlockFade(start: 10, end: 120, topLen: 18, bottomLen: 34)
    blocks[0].layoutSubtreeIfNeeded()
    check(blocks[0].snapshotImage() != nil, "玻璃块能拍静态图（飞进「用过的」用）")
    let small = AIGlassBlock()
    small.radius = 18
    small.frame = NSRect(x: 0, y: 0, width: 36, height: 36)
    small.layoutSubtreeIfNeeded()
    check(true, "36pt 圆钮的圆角和阴影路径不越界（CGPath 不断言）")
}

// ---- 纯逻辑：「打开」白名单、跨轮带卡 ----
do {
    let fm = FileManager.default
    let tmp = NSTemporaryDirectory() + "tapkite-demo-open-\(getpid())"
    try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    func touch(_ name: String, exec: Bool = false) -> String {
        let p = tmp + "/" + name
        fm.createFile(atPath: p, contents: Data("echo hi\n".utf8))
        if exec { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p) }
        return p
    }
    try? fm.createDirectory(atPath: tmp + "/Fake.app", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: tmp + "/Do.workflow", withIntermediateDirectories: true)
    func kind(_ t: AgentCardShell.OpenTarget) -> String {
        switch t {
        case .web: return "web"
        case .file: return "file"
        case .app: return "app"
        case .reveal: return "reveal"
        case .missing: return "missing"
        case .tapkite: return "tapkite"
        case .refused: return "refused"
        }
    }
    let cases: [(String, String, String)] = [
        ("https://example.com/a?b=1", "web", "https 网址"),
        ("http://example.com", "web", "http 网址"),
        ("mailto:hanne@example.com", "web", "mailto:"),
        ("message://%3c1234@example.com%3e", "web", "message:（邮件里的一封信）"),
        ("example.com/agenda", "web", "没写协议的网址当 https"),
        ("javascript:alert(1)", "refused", "javascript: 不开"),
        ("tel:10086", "refused", "别的协议不开"),
        ("x-apple.systempreferences:com.apple.preference.security", "refused", "系统设置的链接不开"),
        ("tapkite-demo-noop://calendar", "refused", "自定义协议不开"),
        ("tapkite://dismiss/6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B", "tapkite", "tapkite:// 是 TapKite 自己办的，不交给系统"),
        (" TapKite://Conversation/x ", "tapkite", "tapkite:// 不分大小写"),
        ("tapkite://daily/today", "tapkite", "还不认识的 tapkite:// 也归 TapKite（办不成时卡片上写原因）"),
        ("", "refused", "空的不开"),
        ("/System/Applications/Calendar.app", "app", "/System/Applications 里的应用"),
        ("file:///System/Applications/Calendar.app", "app", "file:// 写的应用"),
        ("/System/Applications/Calendar.app/Contents/MacOS/Calendar", "reveal", "应用包里的可执行文件只在访达里显示"),
        ("/bin/ls", "reveal", "unix 可执行文件只在访达里显示"),
        (touch("run.sh"), "reveal", "shell 脚本只在访达里显示"),
        (touch("go.command"), "reveal", ".command 只在访达里显示"),
        (touch("tool", exec: true), "reveal", "没扩展名的可执行文件只在访达里显示"),
        (touch("x.terminal"), "reveal", ".terminal 只在访达里显示"),
        (tmp + "/Fake.app", "reveal", "「应用程序」以外的 .app 只在访达里显示"),
        (tmp + "/Do.workflow", "reveal", ".workflow 只在访达里显示"),
        (touch("note.txt"), "file", "普通文件照常打开"),
        (tmp, "file", "文件夹照常打开"),
        ("~", "file", "~ 展开成家目录"),
        (tmp + "/nope.pdf", "missing", "不在了的文件 → 找不到了"),
    ]
    let bad = cases.filter { kind(AgentCardShell.classifyOpen($0.0)) != $0.1 }
    check(bad.isEmpty, "「打开」白名单 \(cases.count) 种目标都归对了类" + (bad.isEmpty ? "" : "：错的 \(bad.map { "\($0.2) → \(kind(AgentCardShell.classifyOpen($0.0)))" })"))
    try? fm.removeItem(atPath: tmp)

    // 跨轮带卡：没拍的决策卡优先、还在栏里的结果卡，最多 8 张；用过的、撤回的、过时的、权限确认卡不带；状态是同一个对象
    let prev = AgentShellRound(question: "上一轮")
    func put(_ id: String, decision: Bool, used: Bool = false, dropped: Bool = false, stale: Bool = false) {
        prev.order.append(id)
        prev.cards[id] = AICard(id: id, type: decision ? .choice : .event, title: id)
        let st = AICardState()
        if used { st.usedAt = Date() }
        if dropped { st.dropped = "用不上了" }
        st.stale = stale
        prev.states[id] = st
    }
    for i in 1...4 { put("r\(i)", decision: false) }
    put("d1", decision: true)
    put("d2", decision: true, used: true)
    put("x", decision: false, dropped: true)
    put("old", decision: false, stale: true)
    for i in 5...9 { put("r\(i)", decision: false) }
    prev.cards["perm-1"] = AICard(id: "perm-1", type: .confirm, title: "允许？")
    prev.states["perm-1"] = AICardState()
    prev.permIDs = ["perm-1"]
    let next = AgentShellRound(question: "这一轮")
    AgentCardShell.carry(from: [prev], into: next, all: false)
    check(next.carried == ["d1", "r1", "r2", "r3", "r4", "r5", "r6", "r7"], "跨轮带卡（你打字开的）：决策卡在前、最多 8 张（\(next.carried)）")
    check(next.carried.allSatisfy { next.states[$0] === prev.states[$0] }, "跨轮带卡：状态是同一个对象")
    check(next.order.isEmpty && next.cardStates.count == 8, "带过来的卡不算这一轮报的，但账本里有")
    check(AICardReplay.leftBehind(AgentCardShell.carryCandidates(prev), card: { prev.cards[$0] }, state: { prev.states[$0] }, has: { next.cards[$0] != nil })
          == ["r8", "r9"], "留在上一轮的两张（卡片栏写「还有 2 张留在上一轮」）")
    // 点卡片按钮另开的、Agent 自己开的一轮：没换话题，全部带过去（用过的、撤回的、过时的、权限确认卡照旧不带）
    let nextAll = AgentShellRound(question: "在卡片「d1」上点了「好」")
    AgentCardShell.carry(from: [prev], into: nextAll, all: true)
    check(nextAll.carried == ["d1"] + (1...9).map { "r\($0)" }, "点卡片按钮开的一轮：全部带过去（\(nextAll.carried)）")
    // 拿回来过的（记在状态里：拿回到第 1 轮）：重新打开、开第 1 轮时就带上，不占 8 张的名额
    prev.states["r9"]?.broughtBack = [1]
    let nextBack = AgentShellRound(question: "这一轮")
    AgentCardShell.carry(from: [prev], into: nextBack, all: false)
    check(nextBack.carried == ["d1", "r1", "r2", "r3", "r4", "r5", "r6", "r7", "r9"] && nextBack.states["r9"] === prev.states["r9"],
          "拿回到第 1 轮的 r9：排在带过来的后面（\(nextBack.carried)）")
    prev.states["r9"]?.broughtBack = []
    // 留下的那几张：之后点卡片按钮另开的一轮（全部带过去）照样算，不然点一下「采用」那一行就没了
    let typedR = AgentShellRound(question: "第三件怎么回事")
    AgentCardShell.carry(from: [prev], into: typedR, all: false)
    let buttonR = AgentShellRound(question: AICardReplay.actionLabel(card: "d1", action: "好"))
    AgentCardShell.carry(from: [prev, typedR], into: buttonR, all: true)
    check(AgentCardShell.leftBehind([prev, typedR]) == ["r8", "r9"], "你打字开的一轮：留下 r8、r9")
    check(AgentCardShell.leftBehind([prev, typedR, buttonR]) == ["r8", "r9"], "再点卡片按钮另开一轮：留下的照样算（\(AgentCardShell.leftBehind([prev, typedR, buttonR]))）")
    check(AgentCardShell.leftBehind([prev, nextAll]).isEmpty && AgentCardShell.leftBehind([prev]).isEmpty, "点按钮开的一轮（全部带过去）、只有一轮：没有留下的")
    // 眼前的排法跟过来（真机：摞起翻到第 7 张点了「采用」，马上另开的一轮让卡片跳回第 1 张）
    check(next.railMode == nil && next.pileTop == nil, "上一轮没选过排法、没翻过：新一轮也没有")
    prev.railMode = .pile
    prev.pileTop = "r6"
    let next2 = AgentShellRound(question: "点了卡片上的按钮")
    AgentCardShell.carry(from: [prev], into: next2, all: true)
    check(next2.railMode == .pile && next2.pileTop == "r6", "摞起翻到的那张、手动选的排法跟到新一轮（\(next2.pileTop ?? "-")）")
    prev.pileTop = "r9"
    let next3 = AgentShellRound(question: "这一轮")
    AgentCardShell.carry(from: [prev], into: next3, all: false)
    check(next3.pileTop == nil, "你打字开的一轮、翻到的那张没带过来（超过 8 张）：新一轮照常挑")
    let next4 = AgentShellRound(question: "在卡片「d1」上点了「好」")
    AgentCardShell.carry(from: [prev], into: next4, all: true)
    check(next4.pileTop == "r9", "点卡片按钮开的一轮：第 9 张也带过来，翻到的还是它")
    check(AgentRail.twoRoom(visible: CGRect(x: 0, y: 0, width: 1122, height: 800), column: 360)
          && !AgentRail.twoRoom(visible: CGRect(x: 0, y: 0, width: 1100, height: 800), column: 360), "两列要 360 + 10 + 728 + 两边 12")
    // 「还有 N 张留在上一轮 · 拿回来」那一行（离屏，不开窗口）：写明几张、哪几张，点「拿回来」报给外壳
    let lb = AgentLeftBehindBlock()
    lb.update(AgentRailModel.LeftBehind(count: 2, titles: ["记忆的改动", "这一轮整理"]))
    check(lb.shownText == "还有 2 张留在上一轮：记忆的改动、这一轮整理", "那一行写的字（\(lb.shownText)）")
    var tapped = 0
    lb.onBringBack = { tapped += 1 }
    lb.bringButton.onPress?()
    check(tapped == 1, "点「拿回来」报出去")
    lb.frame = NSRect(x: 0, y: 0, width: AgentRail.width, height: AgentRail.blockHeight(lb, width: AgentRail.width))
    lb.layoutSubtreeIfNeeded()
    check(lb.bringButton.frame.maxX <= lb.contentView.bounds.maxX + 2 && lb.bringButton.frame.width > 30, "「拿回来」在右边、放得下")
    // 设了 ANSWER_DEMO_SNAPSHOT_DIR：离屏画一张（标题很长时尾部省略，「拿回来」不被挤掉）
    if let dir = snapshotDir {
        lb.update(AgentRailModel.LeftBehind(count: 3, titles: ["记忆的改动", "这一轮整理", "其它项目的进展：一个很长很长的标题看看会不会把按钮挤掉"]))
        lb.appearance = NSAppearance(named: .darkAqua)
        lb.layoutSubtreeIfNeeded()
        let host = NSView(frame: lb.frame.insetBy(dx: -12, dy: -12))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        lb.setFrameOrigin(NSPoint(x: 12, y: 12))
        host.addSubview(lb)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/left_behind_block.png"))
        }
    }
}
// 输入胶囊上的「＋」「指一处」和带上的东西（离屏，不开窗口）：两个钮在话筒左边、「＋」里两行、快捷键、正在指、
// 带上的一样一个小标签插在句子里光标处（和字条一样；折行时胶囊跟着长高）、在输入框里删掉就不带、带满、
// 发出时换成〔第 N 处：…〕〔附件 N：…〕并取走
do {
    let sh = AgentCardShell(appBundleID: nil)
    let cap = sh.capsule
    var tools: [AgentCardShell.CarryTool] = []
    check(cap.add.alphaValue < 0.5 && cap.pick.alphaValue < 0.5, "会话还没接上：两个钮是淡的")
    sh.onCarryTool = { tools.append($0) }
    check(cap.add.alphaValue == 1 && cap.pick.alphaValue == 1, "接上了：亮起来")
    func lay(_ w: CGFloat = AgentShellMetrics.column) -> CGFloat {
        let h = cap.fittingHeight(forWidth: w)
        cap.frame = NSRect(x: 0, y: 0, width: w, height: h)
        cap.needsLayout = true
        cap.layoutSubtreeIfNeeded()
        return h
    }
    func placeholder() -> String { cap.field.placeholderAttributedString?.string ?? "" }
    // 设了 ANSWER_DEMO_SNAPSHOT_DIR：把这一刻的输入胶囊离屏画一张
    func shot(_ name: String) {
        guard let dir = snapshotDir else { return }
        _ = lay()
        cap.appearance = NSAppearance(named: .darkAqua)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: cap.frame.width + 24, height: cap.frame.height + 24))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        let old = cap.superview
        cap.setFrameOrigin(NSPoint(x: 12, y: 12))
        host.addSubview(cap)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        old?.addSubview(cap)
        cap.setFrameOrigin(.zero)
    }
    let h0 = lay()
    shot("capsule_tools")
    check(h0 == AgentShellMetrics.capsule && cap.chips.isEmpty, "什么都没带：一行 48pt，没有小标签（\(h0)）")
    check(!cap.add.isHidden && !cap.pick.isHidden && cap.field.frame.maxX <= cap.add.frame.minX && cap.add.frame.maxX <= cap.pick.frame.minX
          && cap.pick.frame.maxX <= cap.morph.frame.minX, "从左到右：输入框、「＋」、「指一处」、话筒")
    check(cap.field.frame.width >= 200, "输入框还剩 200pt 以上（\(cap.field.frame.width)）")
    check(abs(cap.pick.frame.midY - cap.morph.frame.midY) < 0.6 && abs(cap.add.frame.midY - cap.morph.frame.midY) < 0.6, "三个钮上下对齐")
    check(cap.pick.toolTip?.contains("⌘⇧P") == true, "「指一处」的说明里写着快捷键（\(cap.pick.toolTip ?? "")）")

    let menu = cap.addMenu()
    check(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["指一处", "截一块屏幕", "⌘V 贴图片或文件"], "「＋」里：指一处、截一块屏幕，和一句怎么贴")
    check(menu.items[0].keyEquivalent == "p" && menu.items[1].keyEquivalent == "s"
          && menu.items[0].keyEquivalentModifierMask == [.command, .shift] && menu.items[2].isSeparatorItem && !menu.items[3].isEnabled,
          "两行右边标着 ⌘⇧P / ⌘⇧S，那句说明点不了")
    menu.performActionForItem(at: 0)
    menu.performActionForItem(at: 1)
    check(tools == [.pick, .shot], "点「＋」里的两行报出去（\(tools)）")
    cap.pick.onTap?()
    check(tools.count == 3 && tools.last == .pick, "点「指一处」那个钮也报出去")
    check(sh.handleCarryShortcut("p") && sh.handleCarryShortcut("s") && tools.suffix(2) == [.pick, .shot] && !sh.handleCarryShortcut("x"),
          "⌘⇧P / ⌘⇧S 走同一条路")

    // 正在指：钮亮着、占位字说怎么做；再点一下、按 Esc 都报「指一处」（调用方当成不指了）
    sh.setPicking(true)
    check(cap.pick.isOn && placeholder() == AgentCardShell.pickPlaceholder, "正在指：「指一处」亮着，占位字「\(placeholder())」")
    shot("capsule_picking")
    tools = []
    sh.handleEscape()
    check(tools == [.pick], "正在指时按 Esc：不指了（不清输入、不收卡片）")
    sh.setPicking(false)
    check(!cap.pick.isOn && placeholder() != AgentCardShell.pickPlaceholder, "不指了：钮灭了，占位字换回去")

    // 指了一处：光球还在路上时不出标签；落下是「正在看这里…」，插在句子里光标处；取到了换成那一处的名字
    var sent: [String] = []
    sh.onFollowUp = { sent.append($0) }
    func caret(_ at: Int) {
        sh.window.makeFirstResponder(cap.field)
        cap.field.currentEditor()?.selectedRange = NSRange(location: at, length: 0)
    }
    func raw() -> String { (cap.field.currentEditor() as? NSTextView)?.string ?? cap.field.stringValue }
    cap.setText("把改短一点")
    caret(1)      // 光标在「把」后面
    check(cap.isEditingText, "输入框正在编辑（字段编辑器在）")
    let id = sh.beginCarriedScene(flying: true)
    check(id != nil && cap.tokenIDs.isEmpty && cap.mode == .send, "刚指：光球还在路上，标签没出来；右端是发送")
    sh.setPicking(true)
    check((cap.field.currentEditor()?.selectedRange.location ?? -1) == 1, "正在指：光标留在原处，不跳到句子末尾")
    sh.setPicking(false)
    sh.revealCarried(id ?? 0)
    check(cap.tokenLabels == [AgentCardShell.carryPendingTitle] && raw() == "把\u{FFFC}改短一点", "落下：「正在看这里…」插在光标处（\(raw())）")
    check(cap.chips.isEmpty && cap.text == "把改短一点", "带上的东西不在输入框上面那一排；打的字不算小标签")
    check((cap.field.currentEditor()?.selectedRange.location ?? -1) == 2, "光标停在小标签后面，接着打字")
    check(sh.takeCarried().scenes.isEmpty && cap.tokenIDs.count == 1, "还在看的那一处：这会儿发话不带它，留着跟下一句")
    sh.previewHeadless = true      // 卡片的窗口没开着：预览照走一遍，只是不真把浮窗开出来
    sh.clickToken(id ?? 0)
    check(sh.previewID == nil, "还在看的那一处：点了也没有预览（还没东西可看）")
    let sceneFacts = ComposerSceneFacts(app: "Safari", window: "发布说明", selection: 12, url: "https://example.com/notes", selectionText: "新版日历下周一发布，先看这里")
    sh.finishCarriedScene(id ?? 0, title: "Safari · 选中 12 字", preview: ComposerChips.preview(sceneFacts), payload: "scene-A")
    check(cap.tokenLabels == ["Safari · 选中 12 字"] && raw() == "把\u{FFFC}改短一点", "取到了：标签上写那一处，位置不动")
    check(cap.draft.attribute(.toolTip, at: 1, effectiveRange: nil) == nil, "小标签不再用系统的悬停提示（换成预览）")
    let h1 = lay()
    check(h1 == h0 && cap.chipViews.isEmpty, "标签在句子里：一行放得下，胶囊不长高（\(h0) → \(h1)）")
    shot("capsule_carry_inline")

    // 图片 / 文件、截图：也是句子里的小标签，插在光标处
    caret(raw().count)
    check(sh.addAttachments(["/tmp/tapkite-demo/示意图.png", "/tmp/tapkite-demo/说明.pdf"]) == 2 && sh.addAttachments(["/tmp/tapkite-demo/shot-1.png"], screenshot: true) == 1,
          "带上两个文件、一张截图")
    check(sh.addAttachments(["/tmp/tapkite-demo/说明.pdf"]) == 0, "已经带着的不再加")
    check(cap.tokenLabels == ["Safari · 选中 12 字", "示意图.png", "说明.pdf", "截图"], "一样一个小标签，按在句子里的先后（\(cap.tokenLabels)）")
    let h2 = lay()
    check(h2 > h1 + 10 && abs(cap.morph.frame.maxY - (cap.contentView.bounds.height - 6)) < 0.6, "一行放不下就折行，胶囊跟着长高、话筒贴着下沿（\(h1) → \(h2)）")
    shot("capsule_carry_inline_wrap")

    // 离屏的窗口不是 key，字段编辑器不收按键：直接改它的内容，再照打字那样报一声「字变了」
    func edited(_ body: (NSTextView, NSTextStorage) -> Void) {
        caret(raw().count)      // 上面离屏画图时输入框被挪出过窗口，编辑断了：重新点进去
        guard let tv = cap.field.currentEditor() as? NSTextView, let storage = tv.textStorage else { check(false, "没有字段编辑器"); return }
        body(tv, storage)
        cap.field.textDidChange(Notification(name: NSText.didChangeNotification, object: tv))
    }

    // 小标签的预览（这一样到底带了什么）：点一下出来、留着，再点收起；鼠标停一会儿出来、挪开收起；
    // 点出来留着的不被停出来的顶掉；接着打字、Esc、那一样不带了都收起
    do {
        func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func rects() -> [(id: Int, rect: NSRect)] { _ = lay(); return cap.tokenRects() }
        let ids = cap.tokenIDs
        // 各个小标签在哪：没在编辑（照输入框画字的办法排）和正在编辑（问字段编辑器）两种都认得出，而且对得上
        sh.window.makeFirstResponder(nil)
        let idle = rects()
        check(!cap.isEditingText && idle.map(\.id) == ids && idle.allSatisfy { $0.rect.width > 30 && $0.rect.height >= 12 }, "没在编辑：四个小标签各有自己的位置")
        caret(raw().count)
        let live = rects()
        check(cap.isEditingText && live.map(\.id) == ids, "正在编辑：也是这四个")
        check(zip(idle, live).allSatisfy { abs($0.rect.midX - $1.rect.midX) < 3 && abs($0.rect.midY - $1.rect.midY) < 4 },
              "两种算法落在同一处（\(idle.map { "\(Int($0.rect.midX)),\(Int($0.rect.midY))" }) / \(live.map { "\(Int($0.rect.midX)),\(Int($0.rect.midY))" })）")
        check(Set(live.map { Int($0.rect.midY) }).count >= 2, "折了行：小标签不都在同一行上")
        for (i, r) in live.enumerated() {
            check(cap.token(at: NSPoint(x: r.rect.midX, y: r.rect.midY)) == ids[i], "点在第 \(i + 1) 个小标签中间：认得出是它")
        }
        let fieldBox = cap.field.convert(cap.field.bounds, to: nil)
        check(cap.token(at: NSPoint(x: fieldBox.minX + 6, y: live[0].rect.midY)) == nil, "点在「把」字上：不是小标签")
        // 鼠标挪到小标签上 / 挪开：输入胶囊只在换了一个时报
        var hovers: [Int?] = []
        let wired = cap.onTokenHover
        cap.onTokenHover = { hovers.append($0) }
        func move(_ p: NSPoint) {
            cap.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: 0, windowNumber: sh.window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
        }
        move(NSPoint(x: live[1].rect.midX, y: live[1].rect.midY)); move(NSPoint(x: live[1].rect.midX + 2, y: live[1].rect.midY))
        move(NSPoint(x: fieldBox.minX + 6, y: live[0].rect.midY)); move(NSPoint(x: live[0].rect.midX, y: live[0].rect.midY))
        check(hovers.count == 3 && hovers[0] == ids[1] && hovers[1] == nil && hovers[2] == ids[0], "鼠标挪上去、挪开、挪到另一个上：各报一次（\(hovers)）")
        cap.onTokenHover = wired
        // 点在小标签上：报出去，不挪光标；点在字上：照常
        var clicks: [Int] = []
        let wiredClick = cap.onTokenClick
        cap.onTokenClick = { clicks.append($0) }
        cap.field.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: live[2].rect.midX, y: live[2].rect.midY), modifierFlags: [], timestamp: 0,
                                                     windowNumber: sh.window.windowNumber, context: nil, eventNumber: 7, clickCount: 1, pressure: 1)!)
        check(clicks == [ids[2]], "在输入框上点中小标签：报是哪一个（\(clicks)）")
        cap.onTokenClick = wiredClick

        sh.clickToken(ids[0])
        check(sh.previewID == ids[0] && sh.previewPinned, "点一下那一处：出预览，留着")
        check(sh.previewText?.contains("应用：Safari") == true && sh.previewText?.contains("新版日历下周一发布，先看这里") == true
              && sh.previewText?.contains("网页：https://example.com/notes") == true, "预览里是哪儿、选中的原文都有（\(sh.previewText ?? "nil")）")
        sh.hoverToken(ids[1]); spin(0.5)
        check(sh.previewID == ids[0], "点出来留着的：鼠标停到别的小标签上不顶掉")
        sh.hoverToken(nil); spin(0.3)
        check(sh.previewID == ids[0], "鼠标挪开也留着")
        sh.clickToken(ids[1])
        check(sh.previewID == ids[1] && sh.previewPinned && sh.previewText?.contains("示意图.png") == true, "点另一个：换过去（\(sh.previewText ?? "nil")）")
        sh.clickToken(ids[1])
        check(sh.previewID == nil, "再点一下：收起")

        sh.hoverToken(ids[3]); spin(0.12)
        check(sh.previewID == nil, "鼠标划过去不算（不到 0.35 秒）")
        spin(0.4)
        check(sh.previewID == ids[3] && !sh.previewPinned && sh.previewText?.contains("截下来的一块屏幕") == true, "停一会儿：出预览（截图）")
        sh.hoverToken(ids[2]); spin(0.3)
        check(sh.previewID == ids[2] && sh.previewText?.contains("文件：说明.pdf") == true, "挪到旁边一个：换过去（\(sh.previewText ?? "nil")）")
        sh.hoverToken(nil); spin(0.3)
        check(sh.previewID == nil, "挪开：收起")
        sh.hoverToken(ids[0]); spin(0.5)
        sh.clickToken(ids[0])
        check(sh.previewID == ids[0] && sh.previewPinned, "停出来的预览上点一下 = 留着它")
        sh.hoverToken(nil); spin(0.3)
        check(sh.previewID == ids[0], "留着了：挪开不收")
        let before = raw()
        sh.handleEscape()
        check(sh.previewID == nil && raw() == before && cap.tokenIDs == ids, "Esc：先收预览，输入框里的字和小标签都不动")
        sh.clickToken(ids[0])
        edited { _, storage in storage.append(NSAttributedString(string: "吧", attributes: [.font: NSFont.systemFont(ofSize: 13.5)])) }
        check(sh.previewID == nil && raw().hasSuffix("吧"), "接着打字：预览收起")
        edited { _, storage in storage.deleteCharacters(in: NSRange(location: storage.length - 1, length: 1)) }
        sh.clickToken(ids[1])
        sh.setPicking(true)
        check(sh.previewID == nil, "开始指一处：预览收起")
        sh.setPicking(false)
        sh.clickToken(ids[1])       // 留着它：下面删掉这个小标签时应该跟着收
        check(sh.previewID == ids[1], "再点开「示意图.png」的预览")

        // 浮窗放哪：优先贴在输入胶囊上方对着小标签；上面放不下而下面宽敞就放下方；左右不出屏幕；太长在里面滚
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900), capsuleBox = NSRect(x: 900, y: 300, width: 420, height: 48)
        let a = CarryPreviewPanel.place(natural: 200, anchor: NSRect(x: 1000, y: 316, width: 90, height: 15), capsule: capsuleBox, screen: screen)
        check(a.frame == NSRect(x: 1045 - 165, y: 356, width: 330, height: 200) && !a.scrolls, "上面放得下：贴在胶囊上方 8pt，对着小标签居中（\(a.frame)）")
        let b = CarryPreviewPanel.place(natural: 200, anchor: NSRect(x: 1400, y: 316, width: 30, height: 15), capsule: capsuleBox, screen: screen)
        check(b.frame.maxX == 1432, "靠右边：不出屏幕（\(b.frame)）")
        let top = NSRect(x: 900, y: 800, width: 420, height: 48)
        let c = CarryPreviewPanel.place(natural: 200, anchor: NSRect(x: 1000, y: 816, width: 90, height: 15), capsule: top, screen: screen)
        check(c.frame.maxY == 792 && c.frame.height == 200 && !c.scrolls, "胶囊在屏幕顶上、上面放不下：放下方（\(c.frame)）")
        let d = CarryPreviewPanel.place(natural: 900, anchor: NSRect(x: 1000, y: 316, width: 90, height: 15), capsule: capsuleBox, screen: screen)
        check(d.frame.height == CarryPreviewPanel.maxHeight && d.scrolls && d.frame.minY == 356, "太长：最高 \(Int(CarryPreviewPanel.maxHeight))，在里面滚（\(d.frame)）")
        // 画出来的样子
        let long = String(repeating: "这是选中的一大段话，用来看预览里原文怎么摆。", count: 9)
        let rich = ComposerChips.preview(ComposerSceneFacts(app: "Safari", window: "发布说明", selection: long.count, url: "https://example.com/notes",
                                                            selectionText: long, around: true, links: 2))
        let natural = CarryPreviewPanel.naturalHeight(rich)
        check(natural > 120 && natural < 700, "预览的高度量得出来（\(natural)）")
        if let dir = snapshotDir {
            try? CarryPreviewPanel.image(rich)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/capsule_token_preview.png"))
            try? CarryPreviewPanel.image(rich, height: 150)?.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir + "/capsule_token_preview_scroll.png"))
        }
    }

    // 在输入框里删掉哪个，就不带哪一样
    edited { _, storage in
        let at = (raw() as NSString).range(of: "\u{FFFC}", options: [], range: NSRange(location: 2, length: (raw() as NSString).length - 2)).location
        storage.deleteCharacters(in: NSRange(location: at, length: 1))     // 「示意图.png」那个
    }
    check(cap.tokenLabels == ["Safari · 选中 12 字", "说明.pdf", "截图"] && sh.carried.map(\.title) == ["Safari · 选中 12 字", "说明.pdf", "截图"],
          "删掉句子里的一个小标签：只不带它（\(sh.carried.map(\.title))）")
    check(sh.previewID == nil, "删掉的那个正开着预览：跟着收起")
    // 粘进来带格式的字、别处的图：格式去掉，不认识的对象字符去掉
    edited { _, storage in
        let styled = NSMutableAttributedString(string: "请", attributes: [.font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.red])
        styled.append(NSAttributedString(attachment: NSTextAttachment()))
        storage.insert(styled, at: 0)
    }
    let lead = cap.draft.attributes(at: 0, effectiveRange: nil)
    check(raw().hasPrefix("请把") && (lead[.font] as? NSFont)?.pointSize == 13.5 && cap.tokenIDs.count == 3,
          "粘进来的字换成输入框自己的字体，粘进来的图去掉（\(raw())）")

    // 发出：句子里的小标签换成〔…〕，编号和随这句发出去的各处、附件对得上
    cap.field.sendAction(cap.field.action, to: cap.field.target)
    check(sent == ["请把〔当前场景：Safari · 选中 12 字〕改短一点〔附件 1：说明.pdf〕〔附件 2：截图〕"], "发出去的话（\(sent)）")
    let taken = sh.takeCarried()
    check(taken.scenes.count == 1 && (taken.scenes.first as? String) == "scene-A" && taken.files == ["/tmp/tapkite-demo/说明.pdf", "/tmp/tapkite-demo/shot-1.png"],
          "发出时取走：指的那一处取到的东西、文件的路径（先后和句子里的编号一样）")
    check(cap.tokenIDs.isEmpty && raw().isEmpty && lay() == h0 && cap.mode == .mic, "取走以后：输入框空了，变回一行 48pt、话筒")

    // 只带了东西、没打字：替你说一句；Esc 清掉打的字，带着的还在
    sent = []
    _ = sh.addAttachments(["/tmp/tapkite-demo/a.png"])
    check(cap.tokenLabels == ["a.png"] && cap.mode == .send && !cap.hasText, "只有小标签：也能发")
    cap.field.sendAction(cap.field.action, to: cap.field.target)
    check(sent == ["看一下这个"], "没打字：替你说一句（\(sent)）")
    _ = sh.takeCarried()
    _ = sh.addAttachments(["/tmp/tapkite-demo/b.png"])
    cap.setText("写了一半")
    check(cap.tokenLabels == ["b.png"] && cap.text == "写了一半", "程序换了输入框里的字：带着的小标签补回来")
    sh.handleEscape()
    check(cap.text.isEmpty && cap.tokenLabels == ["b.png"] && sh.carried.count == 1, "Esc 清掉打的字，带着的还在")
    _ = sh.takeCarried()

    // 没取到：标签去掉
    let lost = sh.beginCarriedScene(flying: false)
    check(cap.tokenIDs.count == 1, "不飞（减弱动态）：标签马上出来")
    sh.finishCarriedScene(lost ?? 0, title: "", preview: nil, payload: nil)
    check(cap.tokenIDs.isEmpty && sh.carried.isEmpty, "那一处没取到东西：标签去掉")

    // 带满 8 样：两个钮变淡、再带带不上
    check(sh.addAttachments((1...9).map { "/tmp/tapkite-demo/f\($0).txt" }) == AgentCardShell.carryMax && sh.carryFull, "最多带 8 样")
    check(cap.add.alphaValue < 0.5 && cap.pick.alphaValue < 0.5 && cap.pick.toolTip == AgentCardShell.carryFullHelp, "带满了：两个钮变淡，说明写「\(AgentCardShell.carryFullHelp)」")
    tools = []
    cap.pick.onTap?()
    check(tools.isEmpty && sh.beginCarriedScene(flying: false) == nil, "带满了：点「指一处」不报出去，也带不上")
    let h3 = lay()
    check(cap.tokenIDs.count == 8 && h3 > h0 + 20 && h3 <= h0 + 6 * 20, "8 个小标签折成几行，输入框最多长到 6 行（\(h3)）")
    _ = sh.takeCarried()
    check(!sh.carryFull && cap.add.alphaValue == 1 && cap.tokenIDs.isEmpty, "取走以后又能带了")
}
// ---- 离屏：「往前 N 轮」几百轮时不全部重建；点开的那一轮问题整段折行；收起时只拍露出来的那一截 ----
do {
    // 只拍一截：上半红、下半蓝的翻转视图，拍下半截应该是蓝的（位图方向对）
    final class Halves: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ r: NSRect) {
            NSColor.red.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height / 2).fill()
            NSColor.blue.setFill(); NSRect(x: 0, y: bounds.height / 2, width: bounds.width, height: bounds.height / 2).fill()
        }
    }
    // 放进一个不显示的窗口（只在窗口里拍：不在窗口里的翻转视图，图层坐标是倒过来的，整张拍也是倒的）
    final class Host: NSView { override var isFlipped: Bool { true } }
    let hw = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 100, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
    let host = Host(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
    host.wantsLayer = true
    hw.contentView = host
    let hv = Halves(frame: NSRect(x: 20, y: 30, width: 40, height: 100))
    host.addSubview(hv)
    hv.wantsLayer = true
    hv.layer?.setNeedsDisplay()
    hv.layer?.displayIfNeeded()
    func color(_ img: NSImage?) -> NSColor? {
        guard let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).colorAt(x: cg.width / 2, y: cg.height / 2)?.usingColorSpace(.sRGB)
    }
    let lower = color(AIMotion.snapshot(hv, rect: NSRect(x: 0, y: 60, width: 40, height: 30)))
    let upper = color(AIMotion.snapshot(hv, rect: NSRect(x: 0, y: 10, width: 40, height: 30)))
    check((lower?.blueComponent ?? 0) > 0.8 && (lower?.redComponent ?? 1) < 0.2 && (upper?.redComponent ?? 0) > 0.8 && (upper?.blueComponent ?? 1) < 0.2,
          "静态图只拍一截：拍下半截是下半截、上半截是上半截（\(String(describing: lower)) / \(String(describing: upper))）")
    check(AIMotion.snapshot(hv, rect: NSRect(x: 0, y: 60, width: 40, height: 30))?.size == NSSize(width: 40, height: 30), "只拍一截：图就那一截大")

    let long = String(repeating: "你看一下我们现在准备要改评分标准，", count: 8)
    let items = (0..<200).map { i in
        AgentHistoryItem(question: i == 7 ? long : "第 \(i) 轮问了什么", oneLine: "第 \(i) 轮的结论", time: "10:\(String(format: "%02d", i % 60))",
                         processTitle: "", conclusion: NSAttributedString(string: "结论"), cardLines: [])
    }
    let hb = AgentHistoryBlock()
    hb.frame = NSRect(x: 0, y: 0, width: 360, height: 40)
    func rows() -> [AgentShellTap] {
        hb.contentView.subviews.compactMap { $0 as? AgentShellTap }.filter { r in !r.isHidden && items.contains { $0.question == r.accessibilityLabel() } }
            .sorted { $0.frame.minY < $1.frame.minY }
    }
    func lay() { hb.frame.size.height = hb.fittingHeight(forWidth: 360); hb.layoutSubtreeIfNeeded() }
    hb.update(items: items, open: true, expanded: nil)
    lay()
    let first = rows()
    check(first.count == 200, "展开 200 轮：200 行（\(first.count)）")
    hb.update(items: items, open: false, expanded: nil)
    lay()
    check(rows().isEmpty && hb.frame.height < 50, "收起：那几百行藏起来（不在眼前、点不到）")
    hb.update(items: items, open: true, expanded: nil)
    lay()
    let again = rows()
    check(again.count == 200 && zip(first, again).allSatisfy { $0 === $1 }, "再展开：还是原来那些行，不重建")
    hb.update(items: items, open: true, expanded: 7)
    lay()
    let after = rows()
    let changed = zip(first, after).enumerated().filter { $0.element.0 !== $0.element.1 }.map(\.offset)
    check(changed == [7], "点开一轮：只换那一行（换了 \(changed)）")
    let row7 = after.first { $0.accessibilityLabel() == long }
    let others = after.filter { $0 !== row7 }.map(\.frame.height)
    check((row7?.frame.height ?? 0) > 60 && others.allSatisfy { $0 == 34 }, "点开的那一轮：长问题整段折行、那一行变高（\(row7?.frame.height ?? 0)），别的行照旧一行")
    hb.update(items: items, open: true, expanded: 3)
    lay()
    check(rows().first { $0.accessibilityLabel() == long }?.frame.height == 34, "换点开别的一轮：长问题又收成一行")
    let line = AgentHistoryBlock.summaryLine(items.map(\.question))
    check(line.count < 260 && line.hasPrefix("第 0 轮问了什么 · 第 1 轮问了什么"), "收着时那一行只拼前面露得下的几句（\(line.count) 字）")
}
// 只跑上面这些纯逻辑 / 离屏的检查（不开窗口，用户在用电脑时也能跑）
// 过程块（点开以后排成一条）：Agent 过程中说的话整段写出来，旧的淡、最新的亮；两句话之间的工具调用折成一行「N 步 · …」，
// 点了在原处展开这一段（只放这一段最后的一批、最新的在最下面，更早的点最上面「前面还有 N 步」一批批往前放：几百步的一段点开也只放一批进窗口）；
// 说的话很多时只放最后一批，更早的点「更早的 N 句话」；在跑时最下面一行是此刻这一步和这一段几步，标题那行只写「进行中」；
// 长的话、插话的回复先折着、点这段看全文。离屏，不开窗口。设了 ANSWER_DEMO_SNAPSHOT_DIR 时画几张 process_*.png
/// 过程块离屏画一张（深色底；毛玻璃离屏画不出来，先藏起来）
func processShot(_ pb: AgentProcessBlock, _ name: String, width: CGFloat = 360) {
    guard let dir = snapshotDir else { return }
    let h = pb.fittingHeight(forWidth: width)
    let host = NSView(frame: NSRect(x: 0, y: 0, width: width + 32, height: h + 32))
    host.appearance = NSAppearance(named: .darkAqua)
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.17, blue: 0.24, alpha: 1).cgColor
    let old = pb.superview, at = pb.frame
    pb.frame = NSRect(x: 16, y: 16, width: width, height: h)
    host.addSubview(pb)
    host.layoutSubtreeIfNeeded()
    let fx = allViews(pb).compactMap { $0 as? NSVisualEffectView }.filter { !$0.isHidden }
    fx.forEach { $0.isHidden = true }
    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/process_" + name + ".png"))
    }
    fx.forEach { $0.isHidden = false }
    pb.removeFromSuperview()
    old?.addSubview(pb)
    pb.frame = at
}
let launchTitles = ["读取 ~/Documents/发布会/嘉宾名单.xlsx", "搜索：星河厅 场地报价", "运行 python3 rsvp_check.py 嘉宾名单.xlsx 回执/",
                    "修改 ~/Documents/发布会/预算.numbers", "读取 ~/Documents/发布会/场地合同.pdf"]
/// n 个做完了的工具步骤（标题照发布会准备轮着来）
func launchTools(_ n: Int, from k: Int = 0, prefix: String, status: String = "completed") -> [AgentToolRow] {
    (0..<n).map { i in
        let t = AgentToolRow(id: "\(prefix)\(i)")
        t.update(title: launchTitles[(i + k) % launchTitles.count], kind: .read, status: status, detail: i == 0 ? "外地 8 位：6 位确认，2 位没回" : nil, images: [])
        return t
    }
}
func said(_ s: String) -> AgentNoteView { AgentNoteView(style: .progress, text: s) }
func textColor(_ v: AgentFoldText?) -> NSColor? { v.flatMap { $0.textView.text.length > 0 ? $0.textView.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil } }

// 一轮：说一句、300 步、又说一句、5 步（跑完了）
do {
    let page = AgentProcessBlock.stepPage
    let pb = AgentProcessBlock()
    pb.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    func lay() { pb.frame.size.height = pb.fittingHeight(forWidth: 360); pb.layoutSubtreeIfNeeded() }
    func inWindow(_ all: [AgentItemView]) -> Int { all.filter { $0.superview != nil }.count }
    let say1 = said("我先核一遍嘉宾名单和上周的回执。")
    let run1 = launchTools(300, prefix: "a")
    let say2 = said("名单核对完了，还差 2 位没回复，我先把提醒邮件拟好。")
    let run2 = launchTools(5, from: 1, prefix: "b")
    var m = AgentProcessModel()
    m.title = "用了 305 个工具"
    m.sub = "读文件 · 搜索 · 命令"
    m.icons = ["doc.text", "magnifyingglass", "terminal"]
    m.elapsed = "2 分 40 秒"
    m.steps = [say1] + run1 + [say2] + run2
    pb.update(m)
    lay()
    let closedH = pb.frame.height
    check(inWindow(run1 + run2) == 0 && pb.streamLines.isEmpty, "过程块收着：过程里什么都不放进来")
    m.expanded = true
    let t0 = CFAbsoluteTimeGetCurrent()
    pb.update(m)
    lay()
    let openMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    check(inWindow(run1 + run2) == 0 && pb.shownStepCount == 0, "点开整块：工具调用都折着，一步都不放进来（用了 \(Int(openMs))ms）")
    check(pb.streamLines.map { String($0.prefix(2)) } == ["说：", "› ", "说：", "› "], "排成一条：说的话、折起来的一段、说的话、折起来的一段（\(pb.streamLines.map { String($0.prefix(14)) })）")
    check(pb.messageViews.map(\.fullText) == [say1.text, say2.text], "说的话整段写出来")
    check(pb.runLineViews.map(\.steps) == [300, 5] && pb.runLineViews[0].line.hasPrefix("300 步 · 读取 ~/Documents/发布会/嘉宾名单.xlsx、搜索：星河厅 场地报价"),
          "两句话之间的工具调用折成一行：几步 + 用到了什么（\(pb.runLineViews.first?.line.prefix(40) ?? "-")）")
    check(textColor(pb.messageViews.last) == AgentShellStyle.t1 && textColor(pb.messageViews.first) == AgentShellStyle.t2, "最新的那句亮，之前的淡")
    check(pb.shownTitle == "用了 305 个工具" && pb.shownSub == "读文件 · 搜索 · 命令", "跑完了点开：标题那行照旧（\(pb.shownTitle) · \(pb.shownSub)）")
    processShot(pb, "folded")

    // 点开第一段（300 步）：只放最后一批（最新的在最下面），更早的在最上面「前面还有 N 步」；另一段照旧折着
    var relayouts = 0
    pb.onLayoutChange = { relayouts += 1 }
    var latest: [NSView] = []
    pb.onShowLatest = { latest.append($0) }
    var earlierDY: [CGFloat] = []
    pb.onEarlierSteps = { earlierDY.append($0) }
    let t1 = CFAbsoluteTimeGetCurrent()
    pb.runLineViews[0].onPress?()
    lay()
    let segMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000
    check(pb.shownStepCount == page && run1[299].superview != nil && run1[300 - page].superview != nil && run1[300 - page - 1].superview == nil && run1[0].superview == nil && inWindow(run2) == 0,
          "点开 300 步那一段：放最后 \(page) 步（放进来 \(inWindow(run1)) 步，用了 \(Int(segMs))ms），另一段照旧折着")
    check(relayouts == 1, "点开一段：告诉外壳重排高度")
    check(latest.count == 1 && latest.first === run1[299], "前面还有没放进来的：告诉外壳把最新的那一步滚到眼前")
    check(pb.runLineViews[0].open && pb.moreButtons.count == 1 && pb.moreButtons[0].accessibilityLabel() == "前面还有 \(300 - page) 步 · 再看 \(page) 步",
          "这一段最上面一行写着前面还有多少步（\(pb.moreButtons.first?.accessibilityLabel() ?? "-")）")
    check(pb.moreButtons[0].frame.minY > pb.runLineViews[0].frame.maxY && run1[300 - page].frame.minY > pb.moreButtons[0].frame.maxY
          && run1[300 - page].frame.minX == AgentProcessBlock.stepIndent && run1[299].frame.minY > run1[298].frame.maxY - 1
          && pb.messageViews[1].frame.minY > run1[299].frame.maxY,
          "「前面还有」在那一行下面、每一步往里缩一点排在它下面、最新的一步在最下面；下一句话在最新那一步下面")
    processShot(pb, "segment_open")
    // 往前再放一批：排在上面，眼前那几步的位置由外壳挪回去
    let wasY = run1[300 - page].frame.minY
    pb.moreButtons[0].onPress?()
    lay()
    check(pb.shownStepCount == 2 * page && run1[300 - 2 * page].superview != nil && run1[300 - 2 * page - 1].superview == nil && run1[299].superview != nil,
          "点「前面还有」：往前再放 \(page) 步（放着 \(pb.shownStepCount) 步）")
    check(earlierDY.count == 1 && (earlierDY.first ?? 0) > 0 && abs(run1[300 - page].frame.minY - wasY - (earlierDY.first ?? 0)) < 0.5 && relayouts == 1,
          "新放的排在上面：把多出来的高度告诉外壳（滚动位置跟着往下挪 \(Int(earlierDY.first ?? 0))pt，眼前那几步留在原处）")
    check(pb.moreButtons.first?.accessibilityLabel() == "前面还有 \(300 - 2 * page) 步 · 再看 \(page) 步", "那一行跟着改数（\(pb.moreButtons.first?.accessibilityLabel() ?? "-")）")
    var clicks = 1
    while let b = pb.moreButtons.first, clicks < 20 { b.onPress?(); clicks += 1 }
    lay()
    check(pb.shownStepCount == 300 && pb.moreButtons.isEmpty && run1[0].superview != nil && run1.last?.superview != nil, "一直点到头：这一段全放出来了，那一行没了（点了 \(clicks) 次）")
    // 收起这一段、再点开：又只放最后一批
    pb.runLineViews[0].onPress?()
    lay()
    check(inWindow(run1) == 0 && pb.runLineViews.first?.open == false && latest.count == 1, "再点那一行：这一段收起，每一步都拿掉")
    pb.runLineViews[0].onPress?()
    lay()
    check(pb.shownStepCount == page && pb.moreButtons.count == 1 && run1[299].superview != nil && run1[0].superview == nil && latest.count == 2, "再点开：又只放最后一批")
    // 不到一批的那一段：点开就是全部，没有「前面还有」，也不用滚
    pb.runLineViews[1].onPress?()
    lay()
    check(inWindow(run2) == 5 && pb.moreButtons.count == 1 && latest.count == 2, "5 步的那一段点开：全放出来，不带你滚")
    pb.runLineViews[1].onPress?()
    lay()
    // 整块收起：全拿掉、高度回到原来；再点开整块：点开过的那一段还开着
    m.expanded = false
    pb.update(m)
    lay()
    check(inWindow(run1 + run2) == 0 && pb.messageViews.isEmpty && pb.frame.height == closedH, "整块收起：全拿掉，高度回到原来（\(pb.frame.height) / \(closedH)）")
    m.expanded = true
    pb.update(m)
    lay()
    check(pb.runLineViews.first?.open == true && pb.shownStepCount == page, "整块再点开：刚才点开的那一段照旧开着（放一批）")
    pb.runLineViews[0].onPress?()
    // 标题太长、一行放不下的一步：这一行也能点开，标题整段折行（不留点不开的「…」）
    let longStep = AgentToolRow(id: "long")
    longStep.update(title: "运行 python3 rsvp_check.py --guests 嘉宾名单.xlsx --replies 回执/ --out 待提醒名单.csv --since 上周一", kind: .execute, status: "completed", detail: nil, images: [])
    let shortH = longStep.measure(width: 300)
    check(longStep.titleTruncated, "标题一行放不下：中间省略了")
    longStep.toggleForTest()
    let longH = longStep.measure(width: 300)
    check(!longStep.titleTruncated && longH > shortH + 10, "点这一行：标题整段折行写出来（高 \(Int(shortH)) → \(Int(longH))）")

    // 在跑：最近一句话之后那几步就是最下面那行（转圈 + 此刻这一步 + 这一段几步）
    var live = m
    live.title = "运行 python3 rsvp_check.py 嘉宾名单.xlsx …"
    live.sub = "名单核对完了，还差 2 位没回复，我先把提醒邮件拟好。"
    live.openTitle = "进行中"
    live.spinning = true
    live.elapsed = nil
    live.live = "运行 python3 rsvp_check.py 嘉宾名单.xlsx 回执/"
    pb.update(live)
    lay()
    check(pb.liveLineView?.steps == 5 && pb.liveLineView?.line == "运行 python3 rsvp_check.py 嘉宾名单.xlsx 回执/ · 这一段 5 步",
          "在跑：最下面一行是此刻这一步、这一段几步（\(pb.liveLineView?.line ?? "-")）")
    check(pb.runLineViews.count == 1 && pb.streamLines.last?.hasPrefix("◌ ") == true, "最近一句话之后那几步不再单独折一行，就是最下面那行")
    check(pb.shownTitle == "进行中" && pb.shownSub == "说了 2 句 · 做了 305 步", "点开着在跑：标题那行只写「进行中」和说了几句、做了几步（\(pb.shownTitle) · \(pb.shownSub)）")
    check(pb.currentTitle == live.title, "外壳看的标题还是这一步（收着时写的那个）")
    processShot(pb, "running")
    // 又来了 2 步：算进最下面那行；点它，这一段的每一步在它下面展开；开着时新来的接在后面
    let run3 = launchTools(2, from: 2, prefix: "c")
    live.steps = m.steps + run3
    pb.update(live)
    lay()
    check(pb.liveLineView?.steps == 7, "又来了 2 步：最下面那行「这一段 7 步」")
    pb.liveLineView?.onPress?()
    lay()
    check(pb.shownStepCount == 7 && run3.last?.superview != nil && (run2.first?.frame.minY ?? 0) > (pb.liveLineView?.frame.maxY ?? 1e4), "点最下面那行：这一段的每一步在它下面展开")
    let run4 = launchTools(1, from: 3, prefix: "d", status: "in_progress")
    live.steps += run4
    pb.update(live)
    lay()
    check(pb.shownStepCount == 8 && run4[0].superview != nil, "开着时新来的一步接在后面")
    // Agent 又说了一句：刚才那段定下来折成一行（开着的照旧开着），最下面那行从 0 步算、没东西可点
    let say3 = said("提醒邮件拟好了，时间那一处先空着，等你定。我接着改媒体稿。")
    live.steps += [say3]
    live.live = "在想下一步…"
    pb.update(live)
    lay()
    check(pb.runLineViews.count == 2 && pb.runLineViews[1].steps == 8 && pb.runLineViews[1].open && pb.liveLineView?.steps == 0 && pb.liveLineView?.onPress == nil,
          "又说了一句：刚才那段折成一行（开着的照旧开着），最下面那行重新算、没东西可点")
    check(textColor(pb.messageViews.last) == AgentShellStyle.t1 && textColor(pb.messageViews[1]) == AgentShellStyle.t2, "新说的那句亮，刚才最亮的那句变淡")
    pb.runLineViews[1].onPress?()
    // 跑完：最下面那行没了，标题那行照旧
    live.live = nil
    live.openTitle = nil
    live.spinning = false
    live.title = "用了 308 个工具"
    pb.update(live)
    lay()
    check(pb.liveLineView == nil && pb.shownTitle == "用了 308 个工具" && pb.runLineViews.count == 2, "跑完：最下面那行没了，最后那段折成一行（\(pb.streamLines.map { String($0.prefix(10)) })）")

    // 整轮只有一段、一句话都没说：点开整块就是要看这几步 → 这一段默认开着（正好 stepPage 步全放）；在跑时照样折着（就是最下面那行）
    var f = AgentProcessModel()
    f.title = "用了 \(page) 个工具"
    f.steps = launchTools(page, prefix: "e")
    f.expanded = true
    let pb2 = AgentProcessBlock()
    pb2.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    pb2.update(f)
    check(pb2.shownStepCount == page && pb2.moreButtons.isEmpty && pb2.runLineViews.first?.open == true, "只有一段、没说话：点开就展开这一段（\(page) 步全放，没有「后面还有」）")
    f.live = "读取 ~/Documents/发布会/场地合同.pdf"
    pb2.update(f)
    check(pb2.shownStepCount == 0 && pb2.liveLineView?.steps == page, "同样的一段在跑：折着，就是最下面那行")
}

// 说的话很多（几十句）：只放最后一批，更早的收成最上面一行；思考、计划一直在最上面
do {
    let pb = AgentProcessBlock()
    pb.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    func lay() { pb.frame.size.height = pb.fittingHeight(forWidth: 360); pb.layoutSubtreeIfNeeded() }
    let thought = AgentThoughtView()
    thought.text = "先按到场时间把嘉宾分组，再一组组核对回执。"
    var says: [AgentNoteView] = []
    var steps: [AgentItemView] = [thought]
    for i in 0..<30 {
        let n = said("第 \(i + 1) 组嘉宾的回执核对完了。")
        says.append(n)
        steps.append(n)
        steps += launchTools(2, from: i, prefix: "g\(i)-")
    }
    var m = AgentProcessModel()
    m.title = "用了 60 个工具"
    m.steps = steps
    m.expanded = true
    pb.update(m)
    lay()
    let mp = AgentProcessBlock.messagePage
    check(pb.hiddenMessageCount == 30 - mp && pb.messageViews.count == mp && pb.messageViews.first?.fullText == says[30 - mp].text,
          "30 句话：只放最后 \(mp) 句（藏着 \(pb.hiddenMessageCount) 句）")
    check(pb.streamLines.first?.hasPrefix("□ AgentThoughtView") == true && pb.streamLines.dropFirst().first == "↑ 更早的 \(30 - mp) 句话 · 都放出来",
          "思考在最上面，下面一行「更早的 N 句话」（\(pb.streamLines.prefix(2))）")
    // 跑着时又说了两句：接在后面，前面放进来的不动
    let more = [said("第 31 组嘉宾的回执核对完了。"), said("第 32 组也核对完了。")]
    m.steps += more
    pb.update(m)
    lay()
    check(pb.messageViews.count == mp + 2 && pb.messageViews.first?.fullText == says[30 - mp].text, "又说了两句：接在后面，最上面那句不动")
    var grew: [CGFloat] = []
    pb.onEarlierSteps = { grew.append($0) }
    let anchor = pb.messageViews[0]
    let y0 = anchor.frame.minY
    pb.earlierButton.onPress?()
    lay()
    check(pb.hiddenMessageCount == 0 && pb.earlierButton.isHidden && pb.messageViews.count == 32, "点「更早的」：都放出来了，那一行没了")
    check(grew.count == 1 && grew[0] > 0 && abs((anchor.frame.minY - y0) - grew[0]) < 0.5, "报给外壳的高度 = 原来最上面那句往下挪了多少（\(grew.first ?? -1)）")
    m.expanded = false
    pb.update(m)
    m.expanded = true
    pb.update(m)
    check(pb.hiddenMessageCount == 32 - mp, "收起再点开：又只放最后一批")
}

// 很长的一段话：先折着露前几行（最后一行末尾「…」），点这段本身展开全文；短的不折、不能点
do {
    let pb = AgentProcessBlock()
    pb.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    func lay() { pb.frame.size.height = pb.fittingHeight(forWidth: 360); pb.layoutSubtreeIfNeeded() }
    let long = "嘉宾名单核对完了，下面是要你看一眼的几处：\n" + (1...12).map { "\($0). 第 \($0) 位外地嘉宾：确认到场时间、座位区和要不要接送，结果已经记进名单。" }.joined(separator: "\n")
    var m = AgentProcessModel()
    m.title = "用了 3 个工具"
    m.expanded = true
    m.steps = [said(long)] + launchTools(3, prefix: "h") + [said("好，接着看预算。")]
    pb.update(m)
    lay()
    guard let v = pb.messageViews.first, pb.messageViews.count == 2 else { check(false, "两段话都放进来了"); exit(1) }
    check(v.isCut && v.fullText == long && v.accessibilityRole() == .button && v.onPress != nil, "很长的一段：先折着，字是整段的（读屏读得到全文），这段本身能点")
    check(!pb.messageViews[1].isCut && pb.messageViews[1].onPress == nil, "短的那句不折、不能点")
    let h0 = v.frame.height
    processShot(pb, "long_message")
    var relayouts = 0
    pb.onLayoutChange = { relayouts += 1 }
    v.onPress?()
    lay()
    check(!v.isCut && v.frame.height > h0 + 40 && relayouts == 1, "点这段：整段展开（高 \(Int(h0)) → \(Int(v.frame.height))），外壳跟着重排")
    processShot(pb, "long_message_open")
    v.onPress?()
    lay()
    check(v.isCut && abs(v.frame.height - h0) < 0.5, "再点：折回去")
}

// 外壳：动手前说的话整段记进过程（不截断）；在跑问题时过程块默认点开、跑完收起，点过的照你点的；
// 插话的回复是 Agent 接到插话后说的整段话，接着去调工具时定下来；过程块里长的回复先露 3 行、点开看全文
do {
    let sh = AgentCardShell(appBundleID: nil)
    sh.replaying = true          // 不排窗口（离屏）
    sh.setRunning(true)
    check(sh.processLook.expanded && sh.current.processOpen == nil, "在跑问题：过程块默认点开（Agent 过程中说的话看得见）")
    let first = String(repeating: "嘉宾名单分外地和本地两组核对，", count: 18) + "先看外地的。"
    sh.setMessage(first)
    sh.upsertTool(id: "x1", title: "读取 ~/Documents/发布会/嘉宾名单.xlsx", kind: .read, status: "in_progress", detail: nil, images: [])
    let notes = sh.current.steps.compactMap { $0 as? AgentNoteView }.filter { $0.style == .progress }
    check(notes.count == 1 && notes[0].text == first && first.count > 240, "动手前说的话整段记进过程（\(first.count) 字，不截断、不加「…」）")
    var look = sh.processLook
    check(look.live == "读取 ~/Documents/发布会/嘉宾名单.xlsx" && look.openTitle == "进行中" && look.title.hasPrefix("读取 ~/Documents/发布会/嘉宾名单.xlsx"),
          "在跑：最下面那行写在跑的这一步，点开时标题那行写「进行中」（收着时照旧写这一步：\(look.title)）")
    sh.upsertTool(id: "x1", title: "读取 ~/Documents/发布会/嘉宾名单.xlsx", kind: .read, status: "completed", detail: nil, images: [])
    check(sh.processLook.live == "在想下一步…", "这一步做完、还没下一步：最下面那行写「在想下一步…」")
    // 插话：回复是 Agent 接到这句以后说的整段话（不只第一段、不截断）
    sh.interject("外地嘉宾的酒店也一起看", steering: true)
    let reply = "好，我把外地嘉宾的酒店也一起看。\n\n先按到场时间排：周四到的 5 位、周五上午到的 3 位，酒店都找星河厅附近步行十分钟以内的，"
        + "两人一间的先问清楚愿不愿意合住，订之前把价格和取消规则列出来给你看。"
    sh.setMessage(reply)
    check(sh.current.interjections.last?.reply == reply, "插话的回复：整段（两段都在）")
    sh.upsertTool(id: "x2", title: "搜索：星河厅 附近酒店", kind: .search, status: "in_progress", detail: nil, images: [])
    sh.setMessage(reply + "\n\n找到了 4 家，价格都在预算里。")
    check(sh.current.interjections.last?.reply == reply && sh.current.interjections.last?.replyDone == true, "接着去调工具：回复定下来，后面写的字不算进去")
    check(sh.current.steps.compactMap { ($0 as? AgentNoteView)?.style == .progress ? $0 as? AgentNoteView : nil }.last?.text == reply, "那段回复也记进过程（说的话）")
    look = sh.processLook
    check(look.sub == "第 2 步" && look.live == "搜索：星河厅 附近酒店", "收着时灰字不重复插话的回复（\(look.sub.prefix(20))）")
    // 过程块点开着（在跑时默认）：回复是下面那一条里的一段话，上面一小行「↪ 回你插的话」；插话那行下面不再重复一遍
    let pb = AgentProcessBlock()
    pb.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    func lay() { pb.frame.size.height = pb.fittingHeight(forWidth: 360); pb.layoutSubtreeIfNeeded() }
    pb.update(look)
    lay()
    check(look.expanded && pb.replyViews.isEmpty && pb.messageViews.last?.fullText == reply && pb.messageViews.last?.caption == "回你插的话",
          "点开着：回复在下面那一条里（「↪ 回你插的话」），插话那行下面不重复（\(pb.streamLines.map { String($0.prefix(16)) })）")
    processShot(pb, "interjection_stream")
    // 收着：插话那行下面写整段回复，长的先露 3 行、点开看全文
    look.expanded = false
    pb.update(look)
    lay()
    guard let rv = pb.replyViews.first else { check(false, "收着时插话下面有回复那一行"); exit(1) }
    check(rv.fullText == reply && rv.isCut && rv.onPress != nil, "插话下面那行：字是整段回复，长的先折着、这一行能点")
    processShot(pb, "interjection_reply")
    let rh = rv.frame.height
    rv.onPress?()
    lay()
    let rv2 = pb.replyViews.first
    check(rv2?.isCut == false && (rv2?.frame.height ?? 0) > rh + 20, "点那一行：整段回复展开（高 \(Int(rh)) → \(Int(rv2?.frame.height ?? 0))）")
    // 回复那几行重建（插话的字变了）：开着的照旧开着
    look.interjections[0].cut = true
    pb.update(look)
    lay()
    check(pb.replyViews.first?.isCut == false, "那几行重建以后：点开过的回复照旧开着")
    look.interjections[0].cut = false
    pb.update(look)
    lay()
    processShot(pb, "interjection_reply_open")
    // 点了收起：这一轮照你点的；跑完以后没点过的收起
    sh.process.onToggle?()
    check(!sh.processLook.expanded && sh.current.processOpen == false, "在跑时点了收起：这一轮就收着")
    sh.process.onToggle?()
    check(sh.processLook.expanded && sh.current.processOpen == true, "再点：开着")
    sh.current.processOpen = nil
    sh.setRunning(false)
    look = sh.processLook
    check(!look.expanded && look.live == nil && look.openTitle == nil, "跑完：没点过的收起（结论露出来），最下面那行没了")
    sh.process.onToggle?()
    check(sh.processLook.expanded, "跑完以后点开：开着")
}

// 很长的一段开着时接着跑：新来的接在后面、前面放进来的不动；接出来的比要的多出一整批了，才从前面收掉一批
do {
    let page = AgentProcessBlock.stepPage
    let pb = AgentProcessBlock()
    pb.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    func lay() { pb.frame.size.height = pb.fittingHeight(forWidth: 360); pb.layoutSubtreeIfNeeded() }
    var steps = launchTools(100, prefix: "g")
    var m = AgentProcessModel()
    m.title = "进行中"
    m.spinning = true
    m.live = "运行 make test"
    m.steps = steps
    m.expanded = true
    pb.update(m)
    lay()
    var latest = 0
    pb.onShowLatest = { _ in latest += 1 }
    pb.liveLineView?.onPress?()
    lay()
    check(pb.shownStepCount == page && steps[99].superview != nil && steps[100 - page - 1].superview == nil && latest == 1
          && pb.moreButtons.first?.accessibilityLabel() == "前面还有 \(100 - page) 步 · 再看 \(page) 步", "在跑的一段点开：最后 \(page) 步，最新的在最下面（放着 \(pb.shownStepCount) 步）")
    steps += launchTools(10, from: 1, prefix: "h")
    m.steps = steps
    pb.update(m)
    lay()
    check(pb.shownStepCount == page + 10 && steps[100 - page].superview != nil && steps[109].superview != nil && latest == 1
          && pb.moreButtons.first?.accessibilityLabel() == "前面还有 \(100 - page) 步 · 再看 \(page) 步", "又来了 10 步：接在后面，前面放进来的不动（放着 \(pb.shownStepCount) 步）")
    pb.moreButtons.first?.onPress?()
    lay()
    check(pb.shownStepCount == 2 * page + 10 && steps[100 - 2 * page].superview != nil, "点「前面还有」：往前再放一批（放着 \(pb.shownStepCount) 步）")
    steps += launchTools(page - 10, from: 2, prefix: "i")
    m.steps = steps
    pb.update(m)
    lay()
    check(pb.shownStepCount == 3 * page, "多出来的还没超过一批：不收（放着 \(pb.shownStepCount) 步）")
    steps += launchTools(1, from: 3, prefix: "j")
    m.steps = steps
    pb.update(m)
    lay()
    check(pb.shownStepCount == 2 * page && steps.last?.superview != nil && steps[steps.count - 2 * page - 1].superview == nil,
          "接出来的比要的多出一整批了：从前面收掉，留最后 \(2 * page) 步（放着 \(pb.shownStepCount) 步）")
}

// 子 Agent（Claude Code 的子任务）：子 Agent 里的每一步挂在发起它的那一步下面 —— 那一步下面一行「子任务 · N 步」，点了展开
// （只放最后一批，更早的在最上面「前面还有 N 步」）；折起来那一行、标题那行的几步只数主 Agent 的，另写几个子任务；在跑时最下面那行下面写子任务在做什么
do {
    let page = AgentProcessBlock.stepPage
    let pb = AgentProcessBlock()
    pb.frame = NSRect(x: 0, y: 0, width: 360, height: 60)
    func lay() { pb.frame.size.height = pb.fittingHeight(forWidth: 360); pb.layoutSubtreeIfNeeded() }
    func inWindow(_ all: [AgentItemView]) -> Int { all.filter { $0.superview != nil }.count }
    func task(_ id: String, _ title: String, _ status: String) -> AgentToolRow {
        let t = AgentToolRow(id: id)
        t.update(title: title, kind: .other, status: status, detail: nil, images: [])
        return t
    }
    let say1 = said("嘉宾名单分外地和本地两组，我开两个子任务分头核对回执。")
    let mainSteps = launchTools(2, prefix: "m")
    let taskA = task("taskA", "子任务：核对外地嘉宾的回执", "completed")
    let taskB = task("taskB", "子任务：核对本地嘉宾的回执", "in_progress")
    let kidsA = launchTools(300, from: 1, prefix: "ka")
    let kidsB = launchTools(3, from: 2, prefix: "kb")
    kidsB[2].update(title: "搜索：本地嘉宾 联系电话", kind: .search, status: "in_progress", detail: nil, images: [])
    var m = AgentProcessModel()
    m.title = "用了 4 个工具"
    m.steps = [say1] + mainSteps + [taskA, taskB]
    m.subSteps = ["taskA": kidsA, "taskB": kidsB]
    m.expanded = true
    pb.update(m)
    lay()
    check(pb.runLineViews.count == 1 && pb.runLineViews[0].steps == 4 && pb.runLineViews[0].line.hasPrefix("4 步 · 2 个子任务 · "),
          "子 Agent：折起来那一行只数主 Agent 的 4 步，另写几个子任务（\(pb.runLineViews.first?.line.prefix(24) ?? "-")）")
    check(inWindow(mainSteps + [taskA, taskB] + kidsA + kidsB) == 0, "折着：一步都不放进来")
    pb.runLineViews[0].onPress?()
    lay()
    check(pb.shownStepCount == 4 && inWindow(kidsA + kidsB) == 0 && pb.groupLineViews.count == 2, "点开这一段：主 Agent 的 4 步，子任务折着（放进来 \(pb.shownStepCount) 步）")
    let gA = pb.groupLineViews[0], gB = pb.groupLineViews[1]
    check(gA.line.hasPrefix("子任务 · 300 步 · 搜索：星河厅 场地报价、") && gB.line == "子任务 · 3 步 · 正在：搜索：本地嘉宾 联系电话",
          "发起子 Agent 的那一步下面一行：子任务几步，在做的写正在做哪一步（\(gB.line)）")
    check(gA.frame.minY >= taskA.frame.maxY && gA.frame.maxY <= taskB.frame.minY && gA.frame.minX == AgentProcessBlock.groupIndent,
          "那一行紧贴在发起它的那一步下面、往里缩")
    processShot(pb, "subagent_folded")
    // 点开 300 步的子任务：只放最后一批，更早的在最上面
    let t0 = CFAbsoluteTimeGetCurrent()
    gA.onPress?()
    lay()
    let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
    check(pb.shownStepCount == 4 + page && kidsA[299].superview != nil && kidsA[300 - page].superview != nil && kidsA[300 - page - 1].superview == nil,
          "点开 300 步的子任务：放最后 \(page) 步（用了 \(ms)ms）")
    check(kidsA[299].frame.minX == AgentProcessBlock.subIndent && pb.moreButtons.count == 1 && pb.moreButtons[0].frame.minY > gA.frame.maxY
          && kidsA[300 - page].frame.minY > pb.moreButtons[0].frame.maxY
          && pb.moreButtons[0].accessibilityLabel() == "前面还有 \(300 - page) 步 · 再看 \(page) 步" && taskB.frame.minY > kidsA[299].frame.maxY,
          "子任务的每一步再往里缩，最上面「前面还有」，发起下一个子任务的那一步在子任务最新一步的下面")
    processShot(pb, "subagent_open")
    pb.moreButtons[0].onPress?()
    lay()
    check(pb.shownStepCount == 4 + 2 * page && kidsA[300 - 2 * page].superview != nil && kidsA[300 - 2 * page - 1].superview == nil, "点「前面还有」：子任务往前再放一批")
    gA.onPress?()
    lay()
    check(inWindow(kidsA) == 0 && pb.shownStepCount == 4 && pb.moreButtons.isEmpty, "再点：子任务收起")
    pb.runLineViews[0].onPress?()       // 这一段也收起来
    // 在跑：发起子 Agent 的那一步就是此刻这一步，最下面那行下面一小行写子任务在做什么；标题那行几步只数主 Agent 的
    var live = m
    live.live = "子任务：核对本地嘉宾的回执"
    live.openTitle = "进行中"
    live.spinning = true
    pb.update(live)
    lay()
    check(pb.liveLineView?.steps == 4 && pb.liveLineView?.line == "子任务：核对本地嘉宾的回执 · 这一段 4 步 / 子任务在做：搜索：本地嘉宾 联系电话 · 做了 3 步",
          "在跑：最下面那行下面一小行写子任务在做什么（\(pb.liveLineView?.line ?? "-")）")
    check(pb.shownSub == "说了 1 句 · 做了 4 步 · 2 个子任务", "标题那行只数主 Agent 的步数（\(pb.shownSub)）")
    processShot(pb, "subagent_running")
}

// 外壳：子 Agent 里的一步挂到发起它的那一步下面（不算主 Agent 的一步、不进 toolOrder）；后来的更新不带 parent 照样认得；
// 子 Agent 里又开的子 Agent 挂在最外面那一步下面；发起它的那一步没见过 → 照常当主 Agent 的一步；作废的拿掉；停下时在跑的标成中断
do {
    let sh = AgentCardShell(appBundleID: nil)
    sh.replaying = true          // 不排窗口（离屏）
    sh.setRunning(true)
    sh.setMessage("我开一个子任务核对外地嘉宾的回执。")
    check(sh.upsertTool(id: "task1", title: "子任务：核对外地嘉宾的回执", kind: .other, status: "in_progress", detail: nil, images: []),
          "发起子 Agent 的那一步是主 Agent 的一步")
    var nested = 0
    for i in 0..<5 {
        if !sh.upsertTool(id: "n\(i)", title: launchTitles[i], kind: .read, status: "in_progress", detail: nil, images: [], parent: "task1") { nested += 1 }
    }
    check(nested == 5 && sh.current.toolOrder == ["task1"] && sh.current.subSteps["task1"]?.count == 5,
          "子 Agent 里的 5 步挂在它下面，不算主 Agent 的步数（主 Agent：\(sh.current.toolOrder)）")
    check(!sh.upsertTool(id: "n4", title: launchTitles[4], kind: .read, status: "completed", detail: nil, images: []), "同一步后来的更新不带 parent：照样认得是子 Agent 里的")
    check(!sh.upsertTool(id: "deep", title: "读取 ~/Documents/发布会/座位图.pdf", kind: .read, status: "completed", detail: nil, images: [], parent: "n0")
          && sh.current.subSteps["task1"]?.last?.toolID == "deep" && sh.current.subSteps["n0"] == nil, "子 Agent 里又开的：挂在最外面那一步下面")
    check(sh.upsertTool(id: "lost", title: "读取 ~/Documents/发布会/场地合同.pdf", kind: .read, status: "in_progress", detail: nil, images: [], parent: "没见过的那一步")
          && sh.current.toolOrder == ["task1", "lost"], "发起它的那一步没见过：照常当主 Agent 的一步，不丢")
    let look = sh.processLook
    check(look.subSteps["task1"]?.count == 6 && look.live == "读取 ~/Documents/发布会/场地合同.pdf" && look.title.hasPrefix("读取 ~/Documents/发布会/场地合同.pdf"),
          "过程块：子任务 6 步挂着；此刻这一步只看主 Agent 的（\(look.live ?? "-")）")
    sh.dropTool(id: "n1")
    check(sh.current.subSteps["task1"]?.map(\.toolID) == ["n0", "n2", "n3", "n4", "deep"], "子 Agent 里作废的一步拿掉")
    sh.setRunning(false)
    check(sh.current.subSteps["task1"]?.allSatisfy { !$0.isRunning } == true, "这一轮停下：子 Agent 里还在转的也标成中断")
}

// 卡片夹（应用里卡片栏就是它；离屏，不开窗口：外壳标成 replaying，不排窗口；卡片栏那个窗口只排大小、不显示）：
// 计划 / 现状 / 已完成 三栏、等你拍板的自己点开、点一行在阅读区读、关掉不再自己点开、没看过就撤回的不丢、Agent 标办完的挪到已完成、
// 点开时往外长出阅读区（清单挨着对话那一列不动）、阅读区里的按钮照样交回 Agent
do {
    let sh = AgentCardShell(appBundleID: nil)
    check(sh.folderMode, "卡片夹：这张卡打开时就是卡片夹")
    sh.replaying = true          // 不排窗口（离屏）
    var sent: [String] = []
    sh.onCardAction = { sent.append($0) }
    sh.setRunning(true)
    let plan = "我先把要理的几件列出来。\n```tapkite\n" + #"{"op":"plan","tasks":[{"id":"guests","title":"嘉宾名单核对"},{"id":"budget","title":"预算"},{"id":"seat","title":"座位图"},{"id":"time","title":"定发布时间"}]}"# + "\n```\n"
    sh.setMessage(plan)
    var l = sh.folderList()
    check(l.tab == .plan && l.count(.plan) == 4 && l.count(.now) == 0 && !l.isEmpty, "卡片夹：一轮开头只有计划 → 出现、停在「计划」，4 件（\(l.counts)）")
    check(l.groups.map(\.title) == ["正在做 · 1", "排着的 · 3"] && l.tally == "一共 4 件：做出来 0 件，还有 4 件", "计划：第一件正在做、后面的排着（\(l.groups.map { $0.title ?? "" })，\(l.tally ?? "")）")
    let cards = "```tapkite\n[" + #"{"id":"guests","type":"list","title":"嘉宾名单核对","gist":"外地 8 位：6 位确认，2 位没回","rows":[{"title":"林夏","sub":"确认"},{"title":"唐一苇","sub":"没回 · 周一发过"},{"title":"沈既白","sub":"没回 · 电话没接"}]},"#
        + #"{"id":"budget","type":"metric","title":"预算","big":"+4%","sub":"照这个速度会超","bars":[{"label":"已花","value":86},{"label":"周五","value":129,"base":124}]},"#
        + #"{"id":"time","type":"choice","title":"定发布时间","options":[{"title":"10:00","sub":"云栖厅 · 150 人","actions":[{"title":"定 10:00","do":"agent","style":"primary","say":"发布时间定 10:00"}]},{"title":"14:00","sub":"星河厅 · 200 人","recommended":true,"actions":[{"title":"定 14:00","do":"agent","style":"primary","say":"发布时间定 14:00","done":"定了 14:00"}]}]}"# + "]\n```\n"
    sh.setMessage(plan + cards)
    check(!sh.current.deckOn, "卡片夹：要你拍板的不叠成一摞")
    l = sh.folderList()
    check(l.tab == .now && l.counts == [.plan: 1, .now: 3, .done: 0], "出了卡片：自己换到「现状」；计划剩 1 件、现状 3 张（\(l.counts)）")
    check(l.groups.map { $0.rows.map(\.id) } == [["time"], ["guests", "budget"]] && l.groups.first?.title == "等你拍板 · 1", "现状：等你拍板的在最上面（\(l.groups.map { $0.rows.map(\.id) })）")
    check(l.rows.first { $0.id == "guests" }?.marks == [.fresh("新")], "这一轮跑着时到的、没看过：标「新」")

    // 等你拍板的自己点开一次
    var m = sh.folderModel(floor: 420)
    check(m.reading?.id == "time" && m.caption == "现状 · 等你拍板" && m.reading?.mode == .full, "等你拍板的自己在阅读区点开（\(m.reading?.id ?? "nil")，\(m.caption)）")
    check(m.list.rows.first { $0.id == "time" }?.selected == true, "清单里那一行标着选中")
    let rail = sh.rail
    func lay(_ m: AgentFolderModel, side: AgentRail.Side = .left) -> CGFloat {
        var rm = AgentRailModel()
        rm.folder = m
        rail.setSide(side)
        let h = rail.apply(rm, animated: false)
        rail.layout(x: 200, top: 120, height: h, animated: false)
        rail.folder.layoutSubtreeIfNeeded()
        return h
    }
    func shot(_ name: String) {
        guard let dir = snapshotDir else { return }
        let f = rail.folder
        f.appearance = NSAppearance(named: .darkAqua)
        f.layoutSubtreeIfNeeded()
        let host = NSView(frame: NSRect(x: 0, y: 0, width: f.frame.width + 24, height: f.frame.height + 24))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        let old = f.superview, at = f.frame.origin
        f.setFrameOrigin(NSPoint(x: 12, y: 12))
        host.addSubview(f)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        old?.addSubview(f)
        f.setFrameOrigin(at)
    }
    var h = lay(m)
    let both = AgentFolderView.listWidth + AgentFolderView.gap + AgentFolderView.readWidth
    check(rail.isFolder && rail.currentWidth == both && h == max(rail.folder.listHeight, rail.folder.readHeight) && h < 420,
          "点开着：清单、详情两块并排一共 \(Int(both)) 宽；高度按内容，不拉到对话那一列那么高（宽 \(rail.currentWidth)、高 \(h)，对话那一列 420）")
    let lb = rail.folder.listBlock.frame, rb = rail.folder.readBlock.frame
    check(lb.height == rail.folder.listHeight && rb.height == rail.folder.readHeight && lb.minY == rb.minY && lb.minX - rb.maxX == AgentFolderView.gap,
          "两块各按自己的内容定高、顶边对齐、中间隔 \(Int(AgentFolderView.gap))pt（清单 \(lb.height)、详情 \(rb.height)）")
    check(rail.folder.hitTest(NSPoint(x: rail.folder.frame.minX + rb.maxX + 4, y: rail.folder.frame.minY + 20)) == nil && rail.folder.blockRects.count == 2, "两块之间的缝不接点击；报给外壳的是两块")
    check(rail.view(for: "time")?.chromeless == true && rail.view(for: "time")?.superview != nil && rail.view(for: "guests") == nil, "阅读区里只有正读的那一张卡，不画自己的玻璃")
    check(rail.outerBlocks.isEmpty && rail.innerBlocks.isEmpty, "卡片夹：两列滚动区空着，只有卡片夹这一块")
    check(rail.folder.rowIDs == ["time", "guests", "budget"], "清单里的行（\(rail.folder.rowIDs)）")
    let listLeft = rail.folder.rowView("guests").map { $0.convert($0.bounds, to: rail.folder).minX } ?? -1
    check(listLeft >= AgentFolderView.readWidth, "卡片夹在对话左边：清单在右半边、挨着对话（行的左边 \(listLeft)）")
    shot("folder_reading_decision")

    // 关掉：不再自己点开
    rail.folder.closeButton.onPress?()
    m = sh.folderModel(floor: 420)
    check(m.reading == nil, "点了关闭：阅读区收起，等你拍板的那张不再自己点开")
    h = lay(m)
    check(rail.currentWidth == AgentFolderView.listWidth && h == rail.folder.listHeight && h < 420, "收起后只剩清单：\(Int(AgentFolderView.listWidth)) 宽、有几行就多高（高 \(h)）")
    check(rail.view(for: "time") == nil, "收起后那张卡的视图拿掉了")
    shot("folder_list")

    // 点一行读；算看过
    rail.folder.rowView("guests")?.press()
    m = sh.folderModel(floor: 420)
    check(m.reading?.id == "guests" && m.caption == "现状", "点「嘉宾名单核对」那一行：在阅读区读它")
    check(m.list.rows.first { $0.id == "guests" }?.marks.isEmpty == true, "点开就算看过：「新」没了")
    _ = lay(m, side: .right)
    let listRight = rail.folder.rowView("guests").map { $0.convert($0.bounds, to: rail.folder).maxX } ?? 1e4
    check(listRight <= AgentFolderView.listWidth, "卡片夹在对话右边：清单在左半边（行的右边 \(listRight)）")
    _ = lay(m)
    shot("folder_reading_result")
    // 标注：点开的那张卡上有「说一下」，写的标注是单独一块、跟在详情下面；收起详情后排到清单下面、开头写是哪张卡
    func layAll() -> CGFloat {
        let rm = sh.folderRailModel(floor: 420)
        rail.setSide(.left)
        let h = rail.apply(rm, animated: false)
        rail.layout(x: 200, top: 120, height: h, animated: false)
        rail.folder.layoutSubtreeIfNeeded()
        return h
    }
    check(rail.view(for: "guests")?.onComment != nil && rail.view(for: "guests")?.onLongPress != nil, "卡片夹里点开的卡：「说一下」和长按都在")
    let hNoNote = layAll()
    sh.annotate("guests")
    let rmNote = sh.folderRailModel(floor: 420)
    check(rmNote.notes.map(\.id) == ["guests"] && rmNote.notes.first?.editing == true, "在点开的卡上写标注：交给卡片栏的有这一条、输入框开着")
    let hNote = layAll()
    if let nb = rail.noteView(for: "guests") {
        let rb = rail.folder.readBlock.frame
        check(nb.superview === rail.folder && nb.frame.minX == rb.minX && nb.frame.width == AgentFolderView.readWidth && nb.frame.minY == rb.maxY + AgentFolderView.gap,
              "标注是单独一块，跟在详情那一块下面、一样宽、隔一条缝（\(nb.frame)）")
        check(hNote == max(rail.folder.listHeight, rb.height + AgentFolderView.gap + nb.frame.height) && hNote > hNoNote && rail.folder.blockRects.count == 3,
              "整体高度算上标注那一块；报给外壳的是三块（高 \(hNoNote) → \(hNote)）")
    } else { check(false, "标注那一块排出来了") }
    shot("folder_note")
    // 收起详情：标注还在，排到清单下面、和清单一样宽
    rail.folder.closeButton.onPress?()
    _ = layAll()
    if let nb = rail.noteView(for: "guests") {
        let lb = rail.folder.listBlock.frame
        check(sh.folderRailModel(floor: 420).folder?.reading == nil && nb.frame.minX == lb.minX && nb.frame.width == AgentFolderView.listWidth && nb.frame.minY == lb.maxY + AgentFolderView.gap,
              "收起详情：标注那一块排到清单下面（\(nb.frame)）")
    } else { check(false, "收起详情后标注还在") }
    // 记下一句，再点 ✕ 去掉：那一块拿掉
    rail.noteView(for: "guests")?.onEvent?(.commit("第 2 位改成电话联系"))
    _ = layAll()
    check(sh.folderRailModel(floor: 420).notes.first?.text == "第 2 位改成电话联系" && sh.folderRailModel(floor: 420).notes.first?.editing == false, "回车记下：那一块写着这句")
    rail.noteView(for: "guests")?.onEvent?(.remove)
    _ = layAll()
    check(rail.noteView(for: "guests") == nil && rail.folder.blockRects.count == 1, "标注去掉：那一块没了，只剩清单")
    rail.folder.rowView("guests")?.press()
    m = sh.folderModel(floor: 420)
    _ = lay(m)
    // 换一张：点另一行
    rail.folder.rowView("budget")?.press()
    m = sh.folderModel(floor: 420)
    check(m.reading?.id == "budget", "点另一行：换成读那一张")
    _ = lay(m)
    check(rail.view(for: "budget") != nil && rail.view(for: "guests") == nil, "换了以后只留新的那张卡的视图")
    // 再点正读的那一行 = 收起
    rail.folder.rowView("budget")?.press()
    check(sh.folderModel(floor: 420).reading == nil, "再点正读的那一行：收起")

    // 换栏：点过的留着
    rail.folder.tabView(.plan)?.onPress?()
    m = sh.folderModel(floor: 420)
    check(m.list.tab == .plan && m.list.rows.map(\.title) == ["座位图"] && m.list.rows[0].openable == false, "点「计划」：只剩还没出卡片的那件，不能点（\(m.list.rows.map(\.title))）")
    _ = lay(m)
    check(rail.folder.rowView("plan:seat")?.onPress == nil, "计划里的行不接点击")
    shot("folder_plan")
    rail.folder.tabView(.now)?.onPress?()

    // 没看过就撤回：以前直接拿掉，卡片夹里留在「已完成 · 撤回的」
    sh.folderDismissAll()
    let drop = "```tapkite\n" + #"{"op":"drop","id":"budget","why":"口径不对，重算"}"# + "\n```\n"
    sh.setMessage(plan + cards + drop)
    check(sh.current.states["budget"]?.dropped != nil && sh.current.states["budget"]?.removed == false, "没看过就撤回的：不拿掉")
    l = sh.folderList()
    check(l.counts == [.plan: 1, .now: 2, .done: 1], "撤回的挪到「已完成」（\(l.counts)）")
    // Agent 标办完
    let close = "```tapkite\n" + #"{"op":"close","id":"guests","line":"2 位都回了"}"# + "\n```\n"
    sh.setMessage(plan + cards + drop + close)
    rail.folder.tabView(.done)?.onPress?()
    m = sh.folderModel(floor: 420)
    check(m.list.tab == .done && m.list.groups.map(\.title) == ["办完的 · 1", "撤回的 · 1 · 只能看"], "已完成：办完的、撤回的各一组（\(m.list.groups.map { $0.title ?? "" })）")
    check(m.list.rows.map(\.gist) == ["已结束 · 2 位都回了", "撤回了：口径不对，重算"], "每行写着怎么了结的（\(m.list.rows.map(\.gist))）")
    _ = lay(m)
    rail.folder.rowView("guests")?.press()
    m = sh.folderModel(floor: 420)
    check(m.reading?.id == "guests" && m.reading?.mode == .readOnly && m.caption == "已完成 · 办完的", "办完的点开：只读（\(m.caption)）")
    _ = lay(m)
    shot("folder_done")
    // 撤回的点开：留着原样（只读），最上面写撤回了和原因
    rail.folder.rowView("budget")?.press()
    m = sh.folderModel(floor: 420)
    _ = lay(m)
    let wt = rail.view(for: "budget").map { v in allViews(v).compactMap { $0.accessibilityValue() as? String }.joined(separator: " ") } ?? ""
    check(m.reading?.id == "budget" && m.reading?.mode == .readOnly && m.caption == "已完成 · 撤回的 · 只能看", "撤回的点开：只读（\(m.caption)）")
    check(wt.contains("口径不对，重算") && wt.contains("+4%"), "撤回的那张：写着撤回的原因，原来的内容还在（\(wt.prefix(80))）")
    shot("folder_withdrawn")
    rail.folder.rowView("budget")?.press()       // 收起
    rail.folder.rowView("guests")?.press()       // 回到读办完的那张（下面接着用）
    m = sh.folderModel(floor: 420)
    _ = lay(m)

    // 阅读区里拍板：按钮照样交回 Agent；拍完挪到「已完成 · 你拍板的」
    rail.folder.tabView(.now)?.onPress?()
    rail.folder.rowView("guests")?.press()       // 先收起
    m = sh.folderModel(floor: 420)
    _ = lay(m)
    rail.folder.rowView("time")?.press()
    m = sh.folderModel(floor: 420)
    _ = lay(m)
    check(m.reading?.id == "time" && rail.view(for: "time") != nil, "回到现状、点开「定发布时间」")
    let pressed = rail.view(for: "time").map { pressIn("定 14:00", $0) } ?? false
    check(pressed && sent.count == 1 && sent[0].contains("发布时间定 14:00"), "在阅读区里按「定 14:00」：交回 Agent 的那条消息发出去了（\(sent.first?.prefix(60) ?? "没发")）")
    check(sh.current.states["time"]?.busy.isEmpty == false, "按完在办")
    l = sh.folderList()
    check(l.rows.first { $0.id == "time" }?.marks == [.working("在办")], "清单里那一行标「在办」")
    // 办好了：拍完的那张挪到「已完成 · 你拍板的」，阅读区不留着它（没有下一张等你的 → 收起）
    let status = "```tapkite\n" + #"{"op":"status","id":"time","ok":true,"line":"定了 14:00，星河厅"}"# + "\n```\n"
    sh.setMessage(plan + cards + drop + close + status)
    sh.current.states["time"]?.usedAt = Date(timeIntervalSinceNow: -5)      // 过了飞走前那一小会儿
    m = sh.folderModel(floor: 420)
    check(m.reading == nil, "等你拍板时读着的那张办好了：阅读区收起（\(m.reading?.id ?? "nil")）")
    check(m.list.counts == [.plan: 1, .now: 0, .done: 3], "拍过板的挪到「已完成」（\(m.list.counts)）")
    rail.folder.tabView(.done)?.onPress?()
    m = sh.folderModel(floor: 420)
    check(m.list.groups.first?.title == "你拍板的 · 1" && m.list.rows.first?.gist == "定了 14:00，星河厅", "已完成最上面：你拍板的，写着定了什么（\(m.list.rows.first?.gist ?? "")）")
    _ = lay(m)
    rail.folder.rowView("time")?.press()
    m = sh.folderModel(floor: 420)
    check(m.reading?.id == "time" && m.reading?.mode == .readOnly, "从「已完成」里点开拍过板的那张：只读、留着不自己收起")
    m = sh.folderModel(floor: 420)
    check(m.reading?.id == "time", "再排一次也还在")
}

// 确认卡等着的时候开了新的一轮（后台任务跑完 Agent 自己接着做 / 你又说了一句）：卡跟到新的一轮，照旧点得动
// （出过一次：卡留在上一轮，清单里没有它、阅读区里那张的按钮是灰的）
do {
    let opts = [(id: "allow_once", name: "建这条任务", kind: "allow_once"), (id: "reject_once", name: "不建", kind: "reject_once")]
    func fresh() -> AgentCardShell {
        let sh = AgentCardShell(appBundleID: nil)
        sh.replaying = true
        sh.setRunning(true)
        sh.setMessage("好，我提一条任务，你在旁边的卡片上点一下确认。")
        return sh
    }
    func waitingIDs(_ sh: AgentCardShell) -> [String] {
        sh.folderModel(floor: 420).list.groups.first { $0.title?.hasPrefix("等你拍板") == true }?.rows.map(\.id) ?? []
    }
    // Agent 自己开的一轮
    var sh = fresh()
    var replies: [String?] = []
    sh.askPermission(title: "新建条件任务", detail: nil, options: opts, outlivesRound: true, rows: [(key: "做什么", value: "有新反馈就处理")]) { replies.append($0) }
    sh.setRunning(false)
    check(replies.isEmpty && waitingIDs(sh) == ["perm-1"], "TapKite 自己问的确认卡：这一轮结束了还等着（\(waitingIDs(sh))）")
    let first = sh.current
    sh.beginAgentRound("后台任务有结果了：跑完了")
    sh.setRunning(true)
    sh.setMessage("结果看过了，没问题。")
    sh.setRunning(false)
    var m = sh.folderModel(floor: 420)
    check(sh.current !== first && sh.current.permIDs == ["perm-1"] && first.permIDs.isEmpty && first.cards["perm-1"] == nil, "Agent 自己开了一轮：确认卡跟到新的一轮，上一轮里不再留一张")
    check(waitingIDs(sh) == ["perm-1"], "清单「等你拍板」里还有它（\(m.list.groups.map { $0.title ?? "" })）")
    check(m.reading?.id == "perm-1" && m.reading?.mode == .full && m.caption == "现状 · 等你拍板", "阅读区里那张照旧能按（\(String(describing: m.reading?.mode))，\(m.caption)）")
    check(sh.shelfStatus().line == "等你确认：新建条件任务", "胶囊上照旧写着等你确认（\(sh.shelfStatus().line)）")
    if let a = sh.current.cards["perm-1"]?.actions.first { sh.cardAction("perm-1", key: "a0", action: a) }
    check(replies.count == 1 && replies.first == "allow_once", "点「建这条任务」：回了 allow_once（\(replies)）")
    // 你打字开的一轮、连开两轮
    sh = fresh()
    replies = []
    sh.askPermission(title: "新建条件任务", detail: nil, options: opts, outlivesRound: true) { replies.append($0) }
    sh.setRunning(false)
    sh.appendUser("先说另一件事")
    sh.setRunning(true); sh.setMessage("好。"); sh.setRunning(false)
    sh.appendUser("再说一件")
    sh.setRunning(true); sh.setMessage("好。"); sh.setRunning(false)
    m = sh.folderModel(floor: 420)
    check(replies.isEmpty && sh.current.permIDs == ["perm-1"] && sh.rounds.dropLast().allSatisfy { $0.permIDs.isEmpty }, "你又说了两句：确认卡一路跟到眼前这一轮")
    check(waitingIDs(sh) == ["perm-1"] && m.reading?.mode == .full, "照旧在「等你拍板」、能按")
    // 改掉后面那句：更早问的确认不作废、跟到新的这一句；改掉问它的那一句才作废
    sh.rewind(to: sh.rounds.count - 1, with: "换个说法")
    check(replies.isEmpty && sh.current.permIDs == ["perm-1"] && waitingIDs(sh) == ["perm-1"], "改了后面那句话：更早问的确认卡还在、还等着（\(replies)）")
    sh.dropRounds(from: sh.rounds.count - 1)
    check(replies.isEmpty && sh.current.permIDs == ["perm-1"] && waitingIDs(sh) == ["perm-1"], "拆走后面那一轮：确认卡放回留下的那一轮、还等着")
    sh.rewind(to: 0, with: "从头重说")
    check(replies.count == 1 && replies.first == .some(nil) && sh.current.permIDs.isEmpty, "改掉问它的那一句：这张确认作废（\(replies)）")
    // 后端来的权限请求（不跨轮）：照旧一轮结束就取消
    sh = fresh()
    replies = []
    sh.askPermission(title: "允许执行命令？", detail: "ls", options: opts) { replies.append($0) }
    sh.setRunning(false)
    check(replies.count == 1 && replies.first == .some(nil), "后端来的权限请求：这一轮结束就取消，不跟到下一轮（\(replies)）")
}

if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "static" {
    log(failures.isEmpty ? "纯逻辑检查全部通过" : "纯逻辑检查失败 \(failures.count) 项：\(failures)")
    exit(failures.isEmpty ? 0 : 1)
}

stageStart = Date()

let screen = NSScreen.main ?? NSScreen.screens[0]
// 实时读取：锁屏时菜单栏高度会变，可见区随之变化
var vis: CGRect { ScreenGeometry.visibleFrameCG(screen) }
log("主屏可用区域（CG）：\(vis)\(screenLocked ? "；当前锁屏/显示器休眠，位置类检查仅作参考" : "")")

let answer1 = """
## 结论
**可以**。用 `launchctl` 管理开机启动最稳妥，步骤如下：

1. 新建 plist，放到 `~/Library/LaunchAgents/`
2. 执行加载命令
   - 需要时再 *卸载*
- [x] 已支持登录后自动启动
- [ ] 暂不支持定时任务

```bash
launchctl load ~/Library/LaunchAgents/app.plist
launchctl list | grep app
```

> 提示：修改 plist 后需要先 unload 再 load。

| 命令 | 作用 |
| --- | --- |
| load | 加载 |
| unload | 卸载 |

---
详见 [Apple 文档](https://developer.apple.com/documentation)，~~旧方法~~已弃用。
"""

// ---- 第一张：桌面某处提问，流式输出 ----
let p1 = CGPoint(x: vis.midX - 260, y: vis.minY + 160)
at(0.3) {
    log("show #1 @ \(p1)")
    panel.show(question: "怎么让一个命令行程序在登录后自动启动？最好给出完整步骤和注意事项", near: p1, agentName: "Claude Code")
    check(panel.hasVisibleCard, "show 后 hasVisibleCard = true")
}
let chunks = stride(from: 0, to: answer1.count, by: 14).map { String(answer1.prefix($0 + 14)) }
for (i, c) in chunks.enumerated() { at(0.8 + Double(i) * 0.05) { panel.update(answer: c) } }
let finishAt = 0.8 + Double(chunks.count) * 0.05 + 0.1
at(finishAt) { panel.finish(answer: answer1) }
at(finishAt + 0.3) {
    let ws = cardWindows()
    check(ws.count == 1, "一张卡片可见（\(ws.count)）")
    guard let w = ws.first else { return }
    let f = cgFrame(w)
    log("卡片 #1 CG 帧：\(f)")
    check(f.width >= 320 && f.width <= 520, "宽度在 320~520（\(Int(f.width))，含代码块/表格可放宽）")
    check(f.height <= floor(vis.height * 0.6) + 1, "高度不超过可见高度 60%（\(Int(f.height))）")
    geomCheck(abs(f.minY - (p1.y + 24)) < 1 || f.maxY >= vis.maxY - 9, "卡片在触点下方 24pt（或被夹在屏幕内）")
    geomCheck(vis.contains(f), "卡片在屏幕可见区内")
    check(panel.contains(CGPoint(x: f.midX, y: f.midY)) && !panel.contains(CGPoint(x: f.maxX + 50, y: f.midY)), "contains() 判断正确")
    check(w.backgroundColor.alphaComponent >= 0.01 && !w.ignoresMouseEvents, "窗口背景 alpha ≥ 0.01 且接收鼠标/触摸")
    check(w.canBecomeKey && NSApp.keyWindow == nil, "可成为 key，但出现时不抢键盘焦点")
    snapshot(w, "card1")
    check(!visibleTexts(in: w).contains { $0.contains("Claude Code") || $0.contains("Codex") }, "简单卡片上不写 AI 名称")
}

// ---- 钉住第一张，再问第二个问题：新卡片，不覆盖钉住的 ----
at(finishAt + 0.5) {
    guard let w = cardWindows().first else { return }
    check(press("钉住", in: w), "按下「钉住」")
}
let p2 = CGPoint(x: vis.midX + 240, y: vis.minY + 220)
at(finishAt + 0.8) {
    log("show #2 @ \(p2)")
    panel.show(question: "今天北京天气怎么样？", near: p2, agentName: "Codex")
}
at(finishAt + 0.95) {
    let ws = cardWindows()
    check(!ws.flatMap(visibleTexts).contains { $0.contains("Codex") }, "加载中写「正在思考」，不写 AI 名称")
}
at(finishAt + 1.1) { panel.update(answer: "正在查询北京的天气") }
at(finishAt + 1.6) { panel.fail("网络超时，请稍后再试") }
var secondWindow: NSWindow?
at(finishAt + 2.0) {
    let ws = cardWindows()
    check(ws.count == 2, "钉住的卡片保留，新卡片另开（\(ws.count) 张）")
    secondWindow = ws.first { abs(cgFrame($0).midX - p2.x) < 300 && cgFrame($0).minY > p2.y }
    if let w = secondWindow { snapshot(w, "card2_fail") }
    if let w = secondWindow {
        let f = cgFrame(w)
        panel.handleOutsideInteraction(at: CGPoint(x: f.midX, y: f.midY))
    }
}
at(finishAt + 2.4) {
    check(cardWindows().count == 2, "点在卡片内：不收起")
}

// ---- 第三问：复用未钉住的卡片；长答案在屏幕底部 → 放上方、限高、可滚动 ----
let p3 = CGPoint(x: vis.midX + 120, y: vis.maxY - 50)
let longAnswer = (1...60).map { "\($0). 第 \($0) 条：这是一段比较长的说明文字，用来验证卡片限高之后可以滚动查看。" }.joined(separator: "\n")
at(finishAt + 2.6) {
    log("show #3 @ \(p3)（屏幕底部）")
    panel.show(question: "列出 60 条注意事项", near: p3, agentName: "Claude")
    panel.finish(answer: longAnswer)
}
at(finishAt + 3.1) {
    let ws = cardWindows()
    check(ws.count == 2, "未钉住的卡片被复用（仍为 2 张）")
    check(secondWindow.map { w in ws.contains { $0 === w } } ?? false, "复用的是同一个窗口")
    guard let w = secondWindow else { return }
    let f = cgFrame(w)
    log("卡片 #3 CG 帧：\(f)")
    geomCheck(f.maxY <= p3.y - 24 + 1, "触点下方放不下 → 放在上方")
    geomCheck(abs(f.height - floor(vis.height * 0.6)) <= 1, "长答案限高为可见高度 60%（\(Int(f.height))）")
    if let sv = w.contentView.map(allViews)?.compactMap({ $0 as? NSScrollView }).first, let doc = sv.documentView {
        check(doc.frame.height > sv.contentView.bounds.height + 50, "正文可滚动（文档 \(Int(doc.frame.height)) > 可视 \(Int(sv.contentView.bounds.height))）")
    } else {
        check(false, "找到正文滚动视图")
    }
    snapshot(w, "card3_long")
}

// ---- 点别处：只收起未钉住的 ----
at(finishAt + 3.3) { panel.handleOutsideInteraction(at: CGPoint(x: vis.minX + 5, y: vis.maxY - 5)) }
at(finishAt + 3.7) {
    check(cardWindows().count == 1 && panel.hasVisibleCard, "点在卡片外：未钉住的收起，钉住的保留")
    panel.dismissUnpinned()
}
at(finishAt + 4.0) {
    check(cardWindows().count == 1, "dismissUnpinned 不影响钉住的卡片")
    if let w = cardWindows().first { check(press("关闭", in: w), "按下钉住卡片的「关闭」") }
}
at(finishAt + 4.4) {
    check(cardWindows().isEmpty && !panel.hasVisibleCard, "简单卡片全部关闭")
}

// ================= Agent 对话卡片（中间一列 + 卡片栏） =================

/// 一步一步往下排：每步在上一步之后 delay 秒执行
var steps: [(TimeInterval, () -> Void)] = []
func then(_ delay: TimeInterval, _ b: @escaping () -> Void) { steps.append((delay, b)) }
func later(_ d: TimeInterval, _ b: @escaping () -> Void) {
    let timer = Timer(fire: Date().addingTimeInterval(d), interval: 0, repeats: false) { _ in b() }
    timer.tolerance = 0
    RunLoop.main.add(timer, forMode: .common)
}
/// 像 Agent 一样把累计全文一小段一小段喂给卡片；返回要多久
@discardableResult
func stream(_ text: String, into card: @escaping () -> AgentCard?, chunk: Int = 11, every: TimeInterval = 0.012) -> TimeInterval {
    let chars = Array(text)
    let parts = stride(from: chunk, through: chars.count + chunk - 1, by: chunk).map { String(chars.prefix(min($0, chars.count))) }
    for (i, p) in parts.enumerated() { later(Double(i) * every) { card()?.setMessage(p) } }
    return Double(parts.count) * every
}
func streamTime(_ text: String, chunk: Int = 11, every: TimeInterval = 0.012) -> TimeInterval {
    Double((text.count + chunk - 1) / chunk) * every + 0.05
}

let T = finishAt + 4.8
// 手指在屏幕右边：中间一列被夹在手指左边，卡片栏应该放在左边（离手指远的那边）
var pA: CGPoint { CGPoint(x: vis.maxX - 150, y: vis.minY + 110) }
var agent: AgentCard!
var shell: AgentCardShell { agent.impl }
var stopCount = 0, voiceCount = 0, closeCount = 0
var followUps: [String] = []
var hiddenSent: [String] = []
var cardMessages: [String] = []
var edits: [(Int, String)] = []
var permResult: String?? = .none          // 外层 nil = 还没回调

let reply1 = """
先帮你挑了个时间，分享会也加进日历了。

```tapkite
{"op":"plan","tasks":[{"id":"meet","title":"挑时间"},{"id":"evt","title":"加日历"},{"id":"reply","title":"回邮件"}]}
```

```tapkite
{"id":"meet","type":"choice","title":"挑一个时间","icon":"com.apple.iCal","note":"你和 Hanne 都空",
 "options":[
  {"title":"周四 11/26 15:00–15:30","sub":"前后都没会","recommended":true,
   "preview":{"邀请":"聊聊设计工具 · 30 分钟","给":"Hanne"},
   "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary","say":"给 Hanne 发周四 11/26 15:00–15:30 的会议邀请","busy":"发送中…","done":"邀请已发出"}]},
  {"title":"周五 11/27 10:00–10:30","sub":"10:30 有站会，会比较赶",
   "actions":[{"title":"发周五的邀请","do":"agent","style":"primary","busy":"发送中…","done":"邀请已发出"}]}],
 "none_hint":"都不合适？说一下你想要的"}
```

```tapkite
{"id":"evt","type":"event","title":"日历","icon":"com.apple.iCal","note":"刚刚添加",
 "event":{"title":"设计分享会","date":"2026-11-26","time":"19:30–21:00","place":"南山 LandMark Coffee"},
 "status":"已加到「个人」日历",
 "actions":[{"title":"在日历打开","do":"open","url":"/System/Applications/Calendar.app"}]}
```

```tapkite
{"id":"reply","type":"object","title":"回复草稿","icon":"com.apple.mail","note":"已存进草稿箱",
 "rows":[{"icon":"com.apple.mail","title":"Re: 本周设计分享会","sub":"给 Hanne · 收到，我会准时到。"}],
 "actions":[{"title":"发送给 Hanne","do":"agent","style":"primary","busy":"发送中…","done":"已发送"}]}
```

```tapkite
{"id":"tmp","type":"object","title":"临时笔记","rows":[{"title":"草稿 1"}]}
```

```tapkite
[{"op":"drop","id":"tmp","why":"用不上了"},{"op":"status","id":"evt","ok":true,"line":"已加到「个人」日历 · 提前 15 分钟提醒"}]
```
"""
let reply2 = """
好，邀请发出去了。
```tapkite
{"op":"status","id":"meet","ok":true,"line":"约了 周四 11/26 15:00"}
```
"""
let reply3 = "好，酒店只找陆家嘴附近的。接着订。"

then(T) {
    log("openAgentCard @ \(pA)")
    agent = panel.openAgentCard(question: "这周的事帮我理一下", near: pA, agentName: "Claude Code", appBundleID: "com.apple.mail")
    agent.onStop = { stopCount += 1 }
    agent.onFollowUpVoice = { voiceCount += 1 }
    agent.onClose = { closeCount += 1 }
    agent.onEditMessage = { i, t in edits.append((i, t)) }
    // 与 Coordinator 一致：先接上卡片下面的标注、再取隐藏前缀，再开新一轮 / 记插话
    agent.onFollowUp = { text in
        var text = text
        if let lines = agent.takeNoteLines() {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = t.isEmpty ? lines : t + "\n\n" + lines
        }
        followUps.append(text)
        let steering = agent.isRunning
        hiddenSent.append(agent.hiddenContext(includeLedger: !steering) ?? "")
        if steering { agent.interject(text, steering: true) } else { agent.appendUser(text) }
        agent.setRunning(true)
    }
    agent.onCardAction = { msg in
        cardMessages.append(msg)
        if !agent.isRunning { agent.setRunning(true) }
    }
    agent.setModelInfo("Sonnet 4.5 · medium")
    agent.setRunning(true)
}
then(0.25) {
    check(hasButton("停止", in: shell.window), "运行中：输入胶囊右端是 ■（停止）")
    check(!hasButton("语音追问", in: shell.window), "运行中：没有单独的麦克风钮（右端只有一个钮）")
    check(shell.capsule.field.placeholderAttributedString?.string == "插话：按住说，或轻点输入", "运行中的占位字：插话")
    check(!shell.rail.window.isVisible, "还没有卡片：卡片栏藏着")
    agent.setThought("先看这周的邮件和日历。")
    agent.upsertTool(id: "t1", title: "读邮件：本周设计分享会", kind: .read, status: "in_progress", detail: nil)
}
then(0.2) {
    check(shell.process.currentTitle.hasPrefix("读邮件：本周设计分享会"), "过程块：运行中写当前这一步（\(shell.process.currentTitle)）")
    panel.handleOutsideInteraction(at: CGPoint(x: vis.minX + 5, y: vis.maxY - 5))
}
then(0.2) {
    check(panel.hasVisibleCard && !shell.isClosing, "运行中的 Agent 卡片：点别处不收起")
    agent.upsertTool(id: "t1", title: "读邮件：本周设计分享会", kind: .read, status: "completed", detail: "Hanne：周三晚上 19:30 设计分享会")
    // 插话时还没写完的命令：Agent 放下了、没执行 → 拿掉那一行，不算一步
    agent.upsertTool(id: "tx", title: "正在写命令", kind: .execute, status: "pending", detail: nil)
    agent.dropTool(id: "tx")
    agent.upsertTool(id: "t2", title: "查日历：本周空闲时间", kind: .search, status: "in_progress", detail: nil)
    stream(reply1, into: { agent })
}
then(streamTime(reply1) + 0.1) {
    agent.upsertTool(id: "t2", title: "查日历：本周空闲时间", kind: .search, status: "completed", detail: nil)
    agent.setRunning(false)
}
then(0.45) {
    let texts = visibleTexts(in: shell.window)
    let concl = shell.conclusion.body.subviews.compactMap { $0 as? NSTextView }.first?.string ?? ""
    check(concl.contains("先帮你挑了个时间"), "结论里是正文（\(concl.prefix(30))）")
    check(shell.current.toolOrder == ["t1", "t2"] && shell.current.tools.map(\.toolID) == ["t1", "t2"],
          "作废的工具调用（插话时还没写完）拿掉了、不算一步（\(shell.current.toolOrder)）")
    check(!texts.contains("正在写命令"), "作废的那行不在卡片上")
    check(!texts.contains { $0.contains("```") || $0.contains("{\"") || $0.contains("\"op\"") }, "中间一列没有围栏 / JSON")
    check(shell.rail.window.isVisible, "有卡片了：卡片栏出现")
    check(shell.rail.window.parent === shell.window, "卡片栏是中间一列的子窗口（拖动时一起走）")
    check(shell.rail.folder.readingID == "meet" && shell.rail.view(for: "meet")?.superview != nil, "等你拍板的第一张自己在阅读区点开")
    check(shell.rail.folder.rowIDs == ["meet", "reply", "evt"], "清单顺序：等你拍板的在前，结果卡在后（\(shell.rail.folder.rowIDs)）")
    check(place("tmp", shell) == .withdrawn, "撤回的卡进「已完成」（\(String(describing: place("tmp", shell)))）")
    check(folderRow("tmp", shell)?.gistText == "撤回了：用不上了" && visibleTexts(in: shell.rail.window).contains("临时笔记"), "「已完成」里一行「撤回了：用不上了」（\(folderRow("tmp", shell)?.gistText ?? "没有")）")
    showTab(.now, shell)
    check(shell.current.states["evt"]?.statusLine == "已加到「个人」日历 · 提前 15 分钟提醒", "status 改写了结果卡的状态行")
    check(shell.process.currentTitle == "2 件办好，1 件等你拍板" || shell.process.currentTitle.contains("等你拍板"), "过程块：plan 的进度（\(shell.process.currentTitle)）")
    let mainF = cgFrame(shell.window), railF = cgFrame(shell.rail.window)
    geomCheck(railF.midX < mainF.midX, "卡片栏在离手指远的那边（左边）")
    let pillTop = ScreenGeometry.toCG(shell.window.convertToScreen(shell.pill.convert(shell.pill.bounds, to: nil))).minY
    let railTop = railF.minY + AgentRail.margin.top
    geomCheck(abs(pillTop - railTop) < 1, "卡片栏顶上和问题胶囊对齐（\(Int(pillTop)) / \(Int(railTop))）")
    geomCheck(abs(shell.columnFrameCG.width - 360) < 0.5 && abs(railF.width - AgentRail.margin.left - AgentRail.margin.right - (AgentFolderView.listWidth + AgentFolderView.gap + AgentFolderView.readWidth)) < 0.5,
              "中间一列 360pt、卡片夹 304 + 8 + 328pt（点开着一张）（\(Int(railF.width - AgentRail.margin.left - AgentRail.margin.right))）")
    geomCheck(vis.contains(shell.columnFrameCG), "中间一列在屏幕可见区内")
    geomCheck(shell.columnFrameCG.height <= floor(vis.height * 0.76) + 1, "中间一列不超过可见高度的 76%")
    // 命中：块上才算，块之间的缝不算
    let pill = ScreenGeometry.toCG(shell.window.convertToScreen(shell.pill.convert(shell.pill.bounds, to: nil)))
    let cap = ScreenGeometry.toCG(shell.window.convertToScreen(shell.capsule.convert(shell.capsule.bounds, to: nil)))
    check(panel.cardHit(at: CGPoint(x: pill.midX, y: pill.midY)) == true, "问题胶囊 = 拖动的那块（cardHit = true）")
    check(panel.cardHit(at: CGPoint(x: cap.midX, y: cap.midY)) == false, "输入胶囊在卡片上但不能拖（cardHit = false）")
    check(!panel.contains(CGPoint(x: pill.maxX + 4, y: pill.midY)), "问题胶囊和圆钮之间的缝不算卡片")
    check(!panel.contains(CGPoint(x: cap.midX, y: cap.maxY + 20)), "输入胶囊下面的阴影边不算卡片")
    check(openRow("evt", shell), "点「日历」那一行：在阅读区打开")
    if let ev = shell.rail.view(for: "evt") {
        let r = ScreenGeometry.toCG(ev.window!.convertToScreen(ev.convert(ev.bounds, to: nil)))
        check(panel.contains(CGPoint(x: r.midX, y: r.midY)), "卡片栏里的卡也算卡片（两个窗口都算）")
    } else { check(false, "找到日历结果卡") }
    check(NSApp.keyWindow == nil, "卡片出现与更新都不抢键盘焦点")
    snapshot(shell.window, "agent1_column")
    snapshot(shell.rail.window, "agent1_rail")
}
then(0.1) {
    check(press(shell.process.currentTitle, in: shell.window), "点过程块那一行")
}
then(0.35) {
    let texts = visibleTexts(in: shell.window)
    check(texts.contains("读邮件：本周设计分享会（completed）") && texts.contains("查日历：本周空闲时间（completed）"), "过程块展开：每一步（工具行）")
    check(texts.contains { $0.hasPrefix("用时 ") }, "展开后最下面写用时")
    snapshot(shell.window, "agent1_process_open")
    check(press(shell.process.currentTitle, in: shell.window), "再点一下收起")
}
then(0.35) {
    check(!visibleTexts(in: shell.window).contains("读邮件：本周设计分享会（completed）"), "收起后只剩一行")
    check(pressOn("evt", "在日历打开", shell), "按下结果卡的「在日历打开」")
}
then(0.6) {
    check(shell.current.states["evt"]?.usedAt == nil && place("evt", shell) == .now && nowRows(shell).contains("evt"), "结果卡的「打开」不算用过，还在「现状」")
    if case .app(let u)? = opened.last { check(u.path == "/System/Applications/Calendar.app", "「在日历打开」：/System/Applications 里的应用照常打开") }
    else { check(false, "「在日历打开」：/System/Applications 里的应用照常打开（\(String(describing: opened.last))）") }
    check(pressOn("meet", "发邀请给 Hanne", shell), "按下选项卡的「发邀请给 Hanne」（无障碍）")
    check(cardMessages.count == 1 && cardMessages[0].hasPrefix("【卡片操作】") && cardMessages[0].contains("挑一个时间")
          && cardMessages[0].contains("周四 11/26 15:00–15:30") && cardMessages[0].contains("status 报告 meet"),
          "onCardAction 收到隐藏消息（\(cardMessages.first?.prefix(60) ?? "")…）")
    // 没在跑的时候点的：另开一轮（上一条回答进「往前 N 轮」），问题那句写在哪张卡上点了什么；不算用户说的一句话
    check(followUps.isEmpty && shell.rounds.count == 2 && shell.pill.question == "在卡片「挑一个时间」上点了「发邀请给 Hanne」" && AICardReplay.notSaidByUser(shell.current.question),
          "交回 Agent 不算用户的一句话；另开一轮，写着在哪张卡上点了什么（\(shell.pill.question)）")
    check(shell.running && shell.pill.icon.ring == .run && marks("meet", shell) == [.working("在办")], "问题胶囊在转；清单里那一行标「在办」（\(marks("meet", shell))）")
}
then(0.2) {
    check(place("meet", shell) == .waiting, "交回去还没回报：留在「现状」")
}
then(0.45) {
    check(nowRows(shell).contains("meet") && marks("meet", shell) == [.working("在办")], "过了 0.4 秒也还在「现状」标「在办」（回报了才挪走）")
    stream(reply2, into: { agent })
}
then(streamTime(reply2) + 0.05) {
    agent.setRunning(false)
}
then(0.3) {
    let st = shell.current.states["meet"]
    check(st?.usedLine == "约了 周四 11/26 15:00" && st?.busy.isEmpty == true, "status 回报改写「用过的」那一行（\(st?.usedLine ?? "nil")）")
    check(place("meet", shell) == .decided && folderRow("meet", shell)?.gistText.contains("约了 周四 11/26 15:00") == true, "回报了：挪到「已完成 · 你拍板的」，写着回报那句（\(folderRow("meet", shell)?.gistText ?? "没有")）")
    let concl = shell.conclusion.body.subviews.compactMap { $0 as? NSTextView }.first?.string ?? ""
    check(concl.contains("好，邀请发出去了") && shell.rounds[0].conclusion.contains("先帮你挑了个时间"), "Agent 对卡片操作回的那句是新一轮的结论，上一条回答留在它那一轮，没被顶掉（\(concl)）")
    check(shell.process.superview == nil, "这一轮没用工具：不要过程块")
    check(openRow("meet", shell), "点「已完成」里那一行")
}
then(0.3) {
    check(shell.rail.view(for: "meet")?.mode == .readOnly && visibleTexts(in: shell.rail.window).contains("已完成 · 你拍板的"), "点开看原卡（只读）")
    // 权限 → 清单最上面的确认卡
    agent.setRunning(true)
    agent.askPermission(title: "允许执行命令？", detail: "curl -s 'https://wttr.in/Shanghai?format=3'",
                        options: [(id: "allow_once", name: "允许一次", kind: "allow_once"),
                                  (id: "allow_always", name: "始终允许", kind: "allow_always"),
                                  (id: "reject_once", name: "拒绝", kind: "reject_once")]) { permResult = .some($0) }
}
then(0.35) {
    check(nowRows(shell).first == "perm-1" && place("perm-1", shell) == .waiting, "权限请求 → 清单最上面的确认卡（\(nowRows(shell))）")
    check(folderRow("perm-1", shell)?.row.amber == true && folderRow("perm-1", shell)?.row.lead == .waiting, "确认卡那一行是琥珀的")
    check(openRow("perm-1", shell) && shell.rail.view(for: "perm-1")?.amber == true, "点开：确认卡琥珀描边")
    check(shell.process.currentTitle == "等你确认：允许执行命令？", "过程块：等你确认：…")
    check(shell.pill.icon.ring == .wait, "问题胶囊的图标外圈变琥珀")
    panel.handleOutsideInteraction(at: CGPoint(x: vis.minX + 5, y: vis.maxY - 5))
    snapshot(shell.rail.window, "agent2_permission")
}
then(0.2) {
    check(!shell.isClosing, "有待确认权限：点别处不收起")
    check(press("允许一次", in: shell.rail.window), "按下「允许一次」")
}
then(0.1) {
    if case .some(let r) = permResult { check(r == "allow_once", "权限回调 optionId = allow_once") } else { check(false, "权限回调已触发") }
}
then(0.5) {
    check(place("perm-1", shell) == .decided && !nowRows(shell).contains("perm-1"), "确认卡用过后进「已完成」")
    // 插话
    agent.upsertTool(id: "h1", title: "查酒店：上海", kind: .search, status: "completed", detail: nil)
    agent.interject("酒店离客户近一点", steering: true)
}
then(0.15) {
    let texts = visibleTexts(in: shell.window)
    check(texts.contains("你插了 1 句") && texts.contains("酒店离客户近一点"), "过程块里一行「你插了 1 句」+ 最近一句")
    check(texts.contains("插进去了，Agent 在看…"), "还没回：转圈「插进去了，Agent 在看…」")
    check(shell.rounds.count == 2, "插话不开新一轮")
    snapshot(shell.window, "agent2_interject")
    stream(reply3, into: { agent })
}
then(streamTime(reply3) + 0.1) {
    let texts = visibleTexts(in: shell.window)
    check(texts.contains("好，酒店只找陆家嘴附近的。接着订。"), "插话下面写 Agent 接到这句以后回的整段话")
    agent.setRunning(false)
}
then(0.3) {
    // 全屏层转来的长按落在结果卡上：直接在卡片下面开标注输入框（不再等一次长按）
    check(openRow("evt", shell), "点开「日历」")
    guard let ev = shell.rail.view(for: "evt"), let w = ev.window else { check(false, "找到日历结果卡"); return }
    let r = ScreenGeometry.toCG(w.convertToScreen(ev.convert(ev.bounds, to: nil)))
    let p = CGPoint(x: r.minX + 70, y: r.minY + 22)     // 标题那行，不在按钮上
    check(panel.touchHoldBegan(at: p), "全屏层长按落在卡片上 → touchHoldBegan 接住")
    panel.touchHoldEnded(at: p)
    check(shell.noteEditing == "evt", "长按卡片 → 在「日历」下面开标注输入框")
}
then(0.4) {
    guard let nb = shell.rail.noteView(for: "evt") else { check(false, "标注那一块排出来了"); return }
    let gap = nb.frame.minY - shell.rail.folder.readBlock.frame.maxY
    check(nb.superview === shell.rail.folder && gap >= 0 && gap < 20, "标注那一块紧跟在点开的卡片下面（间距 \(gap)）")
    check(nb.isEditingText, "标注输入框开始打字（第一响应者是它的编辑器）")
    keyCheck(shell.rail.window.isKeyWindow, "标注输入框拿到了键盘")
    check(shell.isOperated("evt", shell.current.states["evt"]!), "正在写标注的卡算「在操作」（新版先挂着）")
    check(!visibleTexts(in: shell.window).contains { $0.contains("标注「日历」") }, "还没写字：输入胶囊上先不列")
    nb.field.stringValue = "改到下午"
}
then(0.2) {
    check(shell.notes.map(\.text) == ["改到下午"], "边打边记（还没回车也算，下次发话照样带上）")
    check(visibleTexts(in: shell.window).contains("\u{FFFC} 标注「日历」"), "输入胶囊左边的小标签写着标注了哪张卡（✎ 是 SF Symbol）")
    check(shell.capsule.field.placeholderAttributedString?.string == "补一句一起发，或直接发送", "有标注时的占位字")
    check(shell.capsule.mode == .send, "只写了标注也能发：右端是发送")
    if let f = shell.rail.noteView(for: "evt")?.field { f.sendAction(f.action, to: f.target) }     // 回车：记下
}
then(0.3) {
    check(shell.noteEditing == nil && shell.notes.map(\.text) == ["改到下午"], "回车记下了")
    check(visibleTexts(in: shell.rail.window).contains("改到下午"), "记下的标注留在卡片下面一行")
    check(shell.capsule.isEditingText, "记下以后键盘回到输入胶囊")
    check(openRow("reply", shell), "点开「回复草稿」")
    shell.annotate("reply")
}
then(0.3) {
    check(shell.noteEditing == "reply" && shell.rail.noteView(for: "reply")?.isEditingText == true, "再给「回复草稿」写一条：它下面开输入框")
    check(shell.rail.noteView(for: "evt")?.superview != nil, "前一条照样留着")
    shell.rail.noteView(for: "reply")?.field.stringValue = "语气随意一点"
    shell.handleEscape()       // Esc：新开的这条不写了
}
then(0.3) {
    check(shell.notes.map(\.id) == ["evt"] && shell.rail.noteView(for: "reply") == nil, "Esc：新开的那条拿掉，记下的那条还在")
    check(!shell.isClosing, "Esc 只收标注，不关卡片")
}
var colH0: CGFloat = 0
let capWithTag = AgentShellMetrics.capsule + AgentCapsuleChip.height      // 写着标注了哪张卡的小标签在输入框上面占一行
then(0.2) {
    // 字多了：输入胶囊折行长高（最多 6 行，再多在框里滚动），中间一列跟着长高
    colH0 = shell.columnFrameCG.height
    check(shell.capsule.frame.height == capWithTag, "一行的输入胶囊 48pt，上面标注的小标签 26pt（\(shell.capsule.frame.height)）")
    shell.capsule.setText(String(repeating: "这段写长一点，看输入框会不会跟着长高。", count: 4))
}
then(0.5) {
    let h = shell.capsule.frame.height, grew = shell.columnFrameCG.height - colH0
    check(h > capWithTag && h <= 140 + AgentCapsuleChip.height, "字多了：输入胶囊折行长高（\(h)）")
    // 已经顶到可见高度的 76%：中间那块让出来（自己滚动），整列不再长
    let capped = shell.columnFrameCG.height >= floor(vis.height * 0.76) - 1
    geomCheck(capped || abs(grew - (h - capWithTag)) < 1, "中间一列跟着长高（多了 \(grew)\(capped ? "，已到最高" : "")）")
    check(shell.capsule.field.frame.height > 2 * 16, "输入框也跟着长高（\(shell.capsule.field.frame.height)）")
    shell.capsule.setText("")
}
then(0.5) {
    check(shell.capsule.frame.height == capWithTag, "清空：变回一行高（\(shell.capsule.frame.height)）")
}
then(0.2) {
    // 拖左右边框改宽度：全屏层转来的一指拖动走 touchDragBegan（鼠标走边上那条 AgentResizeEdge，同一套）
    let col0 = shell.columnFrameCG
    let pR = CGPoint(x: col0.maxX, y: col0.midY), pL = CGPoint(x: col0.minX, y: col0.midY)
    check(shell.resizeEdge(at: pR) == .right && shell.resizeEdge(at: pL) == .left, "左右边框上算「在边上」")
    check(shell.resizeEdge(at: CGPoint(x: col0.maxX, y: col0.minY + 10)) == nil, "问题那一行不算（那里拖动挪卡片、有圆钮）")
    check(shell.resizeEdge(at: CGPoint(x: col0.maxX - 20, y: col0.midY)) == nil, "离边框远一点不算")
    check(panel.cardHit(at: pR) == true, "全屏层：边框上一指拖动 = 交给卡片（cardHit = true）")
    let outside = shell.window.convertPoint(fromScreen: ScreenGeometry.toNS(CGPoint(x: col0.maxX + 4, y: col0.midY)))
    check(shell.window.contentView?.hitTest(outside) is AgentResizeEdge, "鼠标：边框外侧 4pt（透明的地方）也接得住")
    func drag(_ from: CGPoint, _ dx: CGFloat) {
        check(panel.touchDragBegan(at: from), "从边框开始拖（\(Int(from.x))）")
        panel.touchDragMoved(to: CGPoint(x: from.x + dx / 2, y: from.y))
        panel.touchDragMoved(to: CGPoint(x: from.x + dx, y: from.y))
        panel.touchDragEnded()
    }
    // 右边往里拖 100：最窄 320，左边不动
    drag(pR, -100)
    let c1 = shell.columnFrameCG
    check(c1.width == AgentCardShell.minColumn && abs(c1.minX - col0.minX) < 0.5, "右边往里拖：最窄 320，左边不动（\(c1)）")
    check(shell.capsule.frame.width == c1.width && shell.pill.frame.maxX < shell.closeBlock.frame.minX, "各块跟着变窄")
    // 右边往外拖回去
    drag(CGPoint(x: c1.maxX, y: c1.midY), 40)
    let c2 = shell.columnFrameCG
    check(c2.width == col0.width && abs(c2.minX - col0.minX) < 0.5, "右边往外拖：变宽，左边不动（\(c2)）")
    // 左边往里拖 40：右边不动
    drag(CGPoint(x: c2.minX, y: c2.midY), 40)
    let c3 = shell.columnFrameCG
    check(c3.width == col0.width - 40 && abs(c3.maxX - col0.maxX) < 0.5, "左边往里拖：变窄，右边不动（\(c3)）")
    // 双击边框：回到 360（另一边不动）
    shell.resetColumnWidth(keeping: .right)
    let c4 = shell.columnFrameCG
    check(c4.width == AgentShellMetrics.column && abs(c4.maxX - col0.maxX) < 0.5 && abs(c4.minX - col0.minX) < 0.5,
          "双击边框：回到 360，回到原来的位置（\(c4)）")
}
var colBeforeH = CGRect.zero
then(0.2) {
    // 拖底边（输入胶囊的下沿）改高度上限：顶边不动；全屏层转来的一指拖动和鼠标走同一套
    let col0 = shell.columnFrameCG
    colBeforeH = col0
    let pB = CGPoint(x: col0.midX, y: col0.maxY)
    check(shell.resizeEdge(at: pB) == .bottom, "输入胶囊下沿算底边")
    check(shell.resizeEdge(at: CGPoint(x: col0.minX + 6, y: col0.maxY)) != .bottom, "底边两头让开圆角（那里归左右边框）")
    check(shell.resizeEdge(at: CGPoint(x: col0.midX, y: col0.maxY - 24)) == nil, "输入胶囊中间不算")
    let below = shell.window.convertPoint(fromScreen: ScreenGeometry.toNS(CGPoint(x: col0.midX, y: col0.maxY + 4)))
    check(shell.window.contentView?.hitTest(below) is AgentResizeEdge, "鼠标：底边外侧 4pt（透明的地方）也接得住")
    check(panel.touchDragBegan(at: pB), "从底边开始拖")
    panel.touchDragMoved(to: CGPoint(x: pB.x, y: pB.y - 200))
    panel.touchDragMoved(to: CGPoint(x: pB.x, y: pB.y - 2000))
    panel.touchDragEnded()
}
then(0.2) {
    let c = shell.columnFrameCG
    check(shell.heightCap == AgentCardShell.minColumnHeight, "往上拖到头：上限最矮 \(AgentCardShell.minColumnHeight)（\(shell.heightCap ?? -1)）")
    check(c.height <= AgentCardShell.minColumnHeight + 0.5 && abs(c.minY - colBeforeH.minY) < 0.5, "整列跟着变矮，顶边不动（\(c)）")
    check(Settings.shared.aiCardColumnHeight == Double(AgentCardShell.minColumnHeight), "记下来：新开的卡也用这个上限")
    check(AgentCardShell.columnHeightLimit(cap: nil, visible: vis) == floor(vis.height * 0.76), "没拖过：上限是可见高度的 76%")
    check(AgentCardShell.columnHeightLimit(cap: 5000, visible: vis) == floor(vis.height - 16), "拖得比屏幕还高：不超过这块屏幕放得下的")
    // 卡片矮了，展开过程：滚到它的标题那行看不见时，顶上钉一条「收起」
    check(shell.stickyKind == nil && shell.stickyBar.isHidden, "过程收着：顶上没有「收起」")
    check(press(shell.process.currentTitle, in: shell.window), "展开过程")
}
then(0.45) {
    let p = shell.process.frame
    check(shell.current.processOpen == true && shell.stickyKind == nil, "刚展开、标题那行看得见：还没有「收起」那条")
    shell.midScroll.contentView.scroll(to: NSPoint(x: 0, y: p.minY + 50))
    shell.midScroll.reflectScrolledClipView(shell.midScroll.contentView)
}
then(0.3) {
    let p = shell.process.frame
    if p.height > 120 {
        check(shell.stickyKind == .process && !shell.stickyBar.isHidden && shell.stickyBar.alphaValue > 0.9, "滚过了过程的标题那行：顶上钉着「收起」")
        check(shell.stickyBar.text == shell.process.currentTitle, "那条写着过程的标题（\(shell.stickyBar.text)）")
        let bar = ScreenGeometry.toCG(shell.window.convertToScreen(shell.stickyBar.convert(shell.stickyBar.bounds, to: nil)))
        check(panel.cardHit(at: CGPoint(x: bar.midX, y: bar.midY)) == false,
              "全屏层：那条算卡片（点了交给卡片，不当成拖动的那块）")
        check(press("收起：" + shell.process.currentTitle, in: shell.window), "点那条")
    } else {
        check(false, "过程展开后要比 120 高才测得了钉着的那条（\(p.height)）")
    }
}
then(0.45) {
    check(shell.current.processOpen != true && shell.stickyKind == nil, "点了：过程收起，那条收掉")
    check(shell.midScroll.contentView.bounds.minY <= shell.process.frame.minY, "滚回过程的标题那行（\(shell.midScroll.contentView.bounds.minY) / \(shell.process.frame.minY)）")
    shell.resetColumnHeight()       // 双击底边
}
then(0.5) {
    let c = shell.columnFrameCG
    check(shell.heightCap == nil && Settings.shared.aiCardColumnHeight == 0, "双击底边：上限回到默认，新开的卡也回到默认")
    check(abs(c.height - colBeforeH.height) < 1 && abs(c.minY - colBeforeH.minY) < 0.5, "高度回到原来的样子（\(c) / \(colBeforeH)）")
}
then(0.2) {
    // 接着问（不在运行）：新一轮
    let f = shell.capsule.field
    f.stringValue = "按部门再拆一下"
    f.sendAction(f.action, to: f.target)      // 等同于回车
    check(followUps == ["按部门再拆一下\n\n标注「日历」：改到下午"] && f.stringValue.isEmpty, "回车发送追问并清空输入框；标注接在这句后面（\(followUps)）")
    let h = hiddenSent.last ?? ""
    check(h.contains("【卡片标注】") && h.contains("「日历」（id: evt）"), "发出去的隐藏前缀带上标注了哪张卡（id）")
    check(shell.notes.isEmpty && shell.rail.noteView(for: "evt") == nil, "发出去就清掉：卡片下面那一行也没了")
    check(h.contains("【卡片状态】") && h.contains("reply"), "接着问：账本（卡片状态）交到调用方（\(h.prefix(80))…）")
}
then(0.4) {
    let texts = visibleTexts(in: shell.window)
    check(shell.rounds.count == 3 && texts.contains("往前 2 轮"), "接着问 → 新一轮，上一轮进「往前 2 轮」")
    check(shell.pill.question.hasPrefix("按部门再拆一下"), "问题胶囊换成这一轮的问题")
    check(shell.rail.window.isVisible && shell.current.carried == ["reply", "evt"],
          "新一轮：卡片栏带上没拍的「回复草稿」和结果卡「日历」（\(shell.current.carried)）")
    check(nowRows(shell) == ["reply", "evt"] && shell.current.cards["meet"] == nil && shell.current.cards["tmp"] == nil, "了结了的（挑一个时间、临时笔记）不跟到新一轮，「现状」里只有这两张（\(nowRows(shell))）")
    check(place("meet", shell) == .decided && place("tmp", shell) == .withdrawn, "了结了的在「已完成」里照样找得到")
    check(shell.rail.folder.list.groups.map(\.title) == ["等你拍板 · 1", "之前几轮 · 1"], "带过来的结果卡单独一组「之前几轮」（\(shell.rail.folder.list.groups.map { $0.title ?? "" })）")
    check(openRow("evt", shell) && shell.rail.view(for: "evt")?.previousRound == true, "带过来的卡点开标「上一轮 · 」")
    check(shell.rounds[0].order == ["meet", "evt", "reply", "tmp"], "上一轮的卡片和状态留在轮次记录里")
    check(!texts.contains("\u{FFFC} 标注「日历」"), "标注发出去后输入胶囊的小标签去掉")
    snapshot(shell.window, "agent3_round2")
}
then(0.1) {
    agent.setMessage("按部门拆好了。")
    agent.setRunning(false)
}
then(0.3) {
    check(press("往前 2 轮", in: shell.window), "点「往前 2 轮」展开")
}
then(0.3) {
    check(press("在卡片「挑一个时间」上点了「发邀请给 Hanne」", in: shell.window), "点上一轮那一行")
}
then(0.3) {
    check(visibleTexts(in: shell.window).contains { $0.contains("你插话：酒店离客户近一点") && $0.contains("好，酒店只找陆家嘴附近的") }, "上一轮展开：插的话、Agent 回的")
    check(press("这周的事帮我理一下", in: shell.window), "点首问那一行")
}
then(0.3) {
    let texts = visibleTexts(in: shell.window)
    check(texts.contains { $0.contains("· 挑一个时间") } && texts.contains { $0.contains("先帮你挑了个时间") },
          "首问那轮展开：结论和卡片标题")
    if !texts.contains(where: { $0.contains("· 挑一个时间") }) { log("  上一轮展开后的字：\(texts.filter { !$0.isEmpty })") }
    check(hasButton("修改这句", in: shell.window) && hasButton("重说这句", in: shell.window), "上一轮也能修改 / 重说")
    snapshot(shell.window, "agent4_history")
    // 停止
    agent.setRunning(true)
}
then(0.15) {
    check(press("停止", in: shell.window) && stopCount == 1, "按下 ■ 回调 onStop")
}
then(0.1) {
    check(!press("停止", in: shell.window) && stopCount == 1, "停止中重复点按不再回调")
    agent.setRunning(false)
}
then(0.2) {
    // 全屏层转来的长按落在输入胶囊上 = 按住说话（松开 = 结束）
    var holds: [Bool] = []
    agent.onFollowUpVoiceHold = { holds.append($0) }
    let cap = ScreenGeometry.toCG(shell.window.convertToScreen(shell.capsule.convert(shell.capsule.bounds, to: nil)))
    let p = CGPoint(x: cap.minX + 120, y: cap.midY)
    check(panel.touchHoldBegan(at: p), "全屏层长按落在输入胶囊上 → 接住")
    panel.touchHoldMoved(to: p)
    panel.touchHoldEnded(at: p)
    check(holds == [true, false], "长按输入胶囊 = 按住麦克风说话（\(holds)）")
    agent.onFollowUpVoiceHold = nil
}
then(0.1) {
    check(press("语音追问", in: shell.window) && voiceCount == 1, "空闲：右端是麦克风，点了回调 onFollowUpVoice")
    agent.setListening(true)
}
then(0.15) {
    check(hasButton("结束语音追问", in: shell.window), "setListening(true)：右端换成「说完了，发送」")
    agent.setListening(false)
    // 修改这句：点问题胶囊 → 全文 + 修改
    check(shell.pill.accessibilityPerformPress(), "点问题胶囊")
}
then(0.3) {
    check(visibleTexts(in: shell.window).contains { $0.hasPrefix("按部门再拆一下") && $0.contains("标注「日历」：改到下午") } && hasButton("修改这句", in: shell.window), "问题全文（连着标注那一行）+ 「修改」")
    check(shell.detail.editButton.accessibilityPerformPress() && agent.isEditing, "按问题全文上的「修改」进入修改")
}
then(0.2) {
    check(visibleTexts(in: shell.window).contains("修改这句") && shell.capsule.field.stringValue == shell.current.question && shell.capsule.field.stringValue.hasPrefix("按部门再拆一下"), "输入胶囊里放着原话，左边「修改这句」")
    let f = shell.capsule.field
    f.stringValue = "按项目再拆一下"
    f.sendAction(f.action, to: f.target)
    check(edits.count == 1 && edits[0].0 == 2 && edits[0].1 == "按项目再拆一下" && !agent.isEditing, "修改后发出 → onEditMessage(2, …)")
    agent.rewind(to: 2, with: "按项目再拆一下")
}
then(0.3) {
    check(shell.rounds.count == 3 && shell.pill.question == "按项目再拆一下", "rewind：换掉这一轮")
    // 看得见的字里没有 AI 产品名
    let all = visibleTexts(in: shell.window) + visibleTexts(in: shell.rail.window)
    check(!all.contains { $0.contains("Claude Code") || $0.contains("Codex") }, "看得见的字里没有「Claude Code」「Codex」")
    check(shell.pill.icon.toolTip == "Sonnet 4.5 · medium", "图标提示里只写模型和强度")
    // 钉住 / 关闭
    check(press("钉住", in: shell.window), "按下「钉住」")
}
then(0.1) {
    check(hasButton("取消钉住", in: shell.window), "钉住后按钮变「取消钉住」")
    panel.handleOutsideInteraction(at: CGPoint(x: vis.minX + 5, y: vis.maxY - 5))
}
then(0.4) {
    check(!shell.isClosing && closeCount == 0, "钉住的卡：点别处不收起")
    check(press("关闭", in: shell.window), "按下「关闭」")
}
then(0.4) {
    check(closeCount == 1 && !panel.hasVisibleCard, "关闭：onClose 回调一次，两个窗口都收起")
    check(!shell.rail.window.isVisible && !shell.window.isVisible, "中间一列和卡片栏都不在屏幕上")
}

// 空闲且没钉住才在点别处时收起；关闭时还在等的权限回调 nil
var agent2: AgentCard!
var close2 = 0
var perm2: String?? = .none
then(0.2) {
    agent2 = panel.openAgentCard(question: "1+1 等于几？", near: CGPoint(x: vis.minX + 200, y: vis.minY + 140), agentName: "Codex")
    agent2.onClose = { close2 += 1 }
    agent2.setRunning(true)
    agent2.setMessage("等于 **2**。")
}
then(0.4) {
    if let r = agent2.impl.rail.window.isVisible ? Optional(agent2.impl.rail.window) : nil { _ = r }
    panel.handleOutsideInteraction(at: CGPoint(x: vis.maxX - 5, y: vis.maxY - 5))
}
then(0.2) {
    check(!agent2.impl.isClosing, "运行中：点别处不收起")
    agent2.setRunning(false)
    agent2.setPinned(true)
}
then(0.2) {
    panel.handleOutsideInteraction(at: CGPoint(x: vis.maxX - 5, y: vis.maxY - 5))
}
then(0.3) {
    check(!agent2.impl.isClosing, "空闲但钉住：点别处不收起")
    agent2.setPinned(false)
    agent2.askPermission(title: "允许写入文件？", detail: "~/Desktop/a.md", options: [(id: "allow_once", name: "允许", kind: "allow_once"), (id: "reject_once", name: "拒绝", kind: "reject_once")]) { perm2 = .some($0) }
}
then(0.3) {
    panel.handleOutsideInteraction(at: CGPoint(x: vis.maxX - 5, y: vis.maxY - 5))
}
then(0.3) {
    check(!agent2.impl.isClosing, "有待确认权限：点别处不收起")
    agent2.declinePermissions()
}
then(0.1) {
    if case .some(let r) = perm2 { check(r == "reject_once", "declinePermissions → 回调「拒绝一次」") } else { check(false, "declinePermissions 已回调") }
    panel.handleOutsideInteraction(at: CGPoint(x: vis.maxX - 5, y: vis.maxY - 5))
}
then(0.4) {
    check(close2 == 1 && !panel.hasVisibleCard, "空闲且没钉住：点别处收起并回调 onClose")
    agent2.setMessage("关闭后调用句柄应被安全忽略")
    // 没用工具、但插过话的一轮做完了：过程块还在（插的话、Agent 回的在里面），标题得写着字
    agent2 = panel.openAgentCard(question: "帮我起个标题", near: CGPoint(x: vis.minX + 200, y: vis.minY + 140), agentName: "Codex")
    agent2.setRunning(true)
    agent2.interject("短一点", steering: true)
    agent2.setMessage("好，那就叫「周三见」。")
    agent2.setRunning(false)
}
then(0.4) {
    let p = agent2.impl.process
    check(p.superview != nil && visibleTexts(in: agent2.impl.window).contains { $0.contains("短一点") }, "插过话的一轮做完：过程块还在，写着插的话")
    check(!p.currentTitle.isEmpty, "没用工具、插过话的一轮做完：过程块标题写着字（「\(p.currentTitle)」）")
    snapshot(agent2.impl.window, "agent2_interject_no_tool")
    agent2.close()
}

// ---- 卡片栏（2b）：栏头、摞起 / 收起 / 摊开、两列、点击穿透、找不到了、跨轮带卡 ----
/// 中间一列 + 卡片栏拼成一张图（按算好的位置；毛玻璃离屏画不出来：先藏起来，底下铺一层深色桌面）
func snapshotPair(_ sh: AgentCardShell, _ name: String) {
    guard let dir = snapshotDir, let cv = sh.window.contentView else { return }
    let cm = AgentShellMetrics.margin, rm = AgentRail.margin
    var parts: [(NSView, CGRect)] = [(cv, CGRect(x: sh.columnFrameCG.minX - cm.left, y: sh.columnFrameCG.minY - cm.top, width: cv.bounds.width, height: cv.bounds.height))]
    if sh.rail.window.isVisible, let rv = sh.rail.window.contentView, let rf = sh.railFrameCG {
        parts.append((rv, CGRect(x: rf.minX - rm.left, y: rf.minY - rm.top, width: rv.bounds.width, height: rv.bounds.height)))
    }
    let all = parts.map(\.1).reduce(parts[0].1) { $0.union($1) }.insetBy(dx: -20, dy: -20)
    let reps: [(NSBitmapImageRep, CGRect)] = parts.compactMap { v, f in
        let fx = allViews(v).compactMap { $0 as? NSVisualEffectView }.filter { !$0.isHidden }
        fx.forEach { $0.isHidden = true }
        // 画布的网页离屏画不出来：拍之前盖上它自己的截图
        let canvases = allViews(v).compactMap { $0 as? AICanvasView }.filter { $0.beginSnapshot() }
        defer { fx.forEach { $0.isHidden = false }; canvases.forEach { $0.endSnapshot() } }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return (rep, f.offsetBy(dx: -all.minX, dy: -all.minY))
    }
    let img = NSImage(size: all.size, flipped: true) { r in
        NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.19, blue: 0.31, alpha: 1), NSColor(srgbRed: 0.26, green: 0.17, blue: 0.27, alpha: 1)])?.draw(in: r, angle: 90)
        for (rep, f) in reps { rep.draw(in: f, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        return true
    }
    guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}
/// 窗口内容在某点（CG）的不透明度（离屏渲染：画不出图层阴影，阴影另外查）
func contentAlpha(_ w: NSWindow, _ rep: NSBitmapImageRep, _ p: CGPoint) -> CGFloat {
    guard let root = w.contentView else { return 0 }
    let vp = root.convert(w.convertPoint(fromScreen: ScreenGeometry.toNS(p)), from: nil)
    guard root.bounds.contains(vp) else { return 0 }
    let x = Int(vp.x * CGFloat(rep.pixelsWide) / root.bounds.width), y = Int(vp.y * CGFloat(rep.pixelsHigh) / root.bounds.height)
    return rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
}
/// 窗口里看得见的图层阴影各画到哪（CG，阴影范围按 2 倍模糊半径估）
func shadowExtents(_ w: NSWindow) -> [CGRect] {
    guard let root = w.contentView, let rl = root.layer else { return [] }
    var out: [CGRect] = []
    func walk(_ l: CALayer) {
        guard !l.isHidden, l.opacity > 0.01 else { return }
        if l.shadowOpacity > 0.01, (l.shadowColor?.alpha ?? 0) > 0.01 {
            let base = l.shadowPath?.boundingBoxOfPath ?? l.bounds
            let r = base.offsetBy(dx: l.shadowOffset.width, dy: l.shadowOffset.height).insetBy(dx: -2 * l.shadowRadius, dy: -2 * l.shadowRadius)
            out.append(ScreenGeometry.toCG(w.convertToScreen(root.convert(l.convert(r, to: rl), to: nil))))
        }
        (l.sublayers ?? []).forEach(walk)
    }
    walk(rl)
    return out
}
/// 块外 1pt：不算卡片、窗口内容完全透明、没有图层阴影（确认卡的琥珀光晕附近不算）
func clickThroughChecks(_ sh: AgentCardShell, _ what: String) {
    let wins = [sh.window, sh.rail.window].filter(\.isVisible)
    let rects = sh.blockRectsCG()
    let glass = wins.flatMap { w in w.contentView.map(allViews) ?? [] }.compactMap { $0 as? AIGlassBlock }.filter { !$0.isHiddenOrHasHiddenAncestor }
    let amber = glass.filter(\.drawsGlow).compactMap { b in b.window.map { ScreenGeometry.toCG($0.convertToScreen(b.convert(b.bounds, to: nil))).insetBy(dx: -30, dy: -30) } }
    var pts: [CGPoint] = []
    for r in rects {
        pts += [CGPoint(x: r.midX, y: r.minY - 1), CGPoint(x: r.midX, y: r.maxY + 1), CGPoint(x: r.minX - 1, y: r.midY), CGPoint(x: r.maxX + 1, y: r.midY),
                CGPoint(x: r.minX - 1, y: r.minY - 1), CGPoint(x: r.maxX + 1, y: r.maxY + 1), CGPoint(x: r.minX + 30, y: r.maxY + 4)]
    }
    pts = pts.filter { p in !rects.contains { $0.contains(p) } && !amber.contains { $0.contains(p) } }
    // 对话那一列的左右边框和底边外侧几个点能抓着拖（改宽度、高度上限），那里本来就算卡片
    let grabbable = pts.filter { sh.resizeEdge(at: $0) != nil }
    let col = sh.columnFrameCG
    check(grabbable.allSatisfy { p in col.insetBy(dx: -10, dy: -10).contains(p) && !col.insetBy(dx: 10, dy: 10).contains(p) }, "\(what)：块外算卡片的只有对话那一列边上能拖的那一圈（\(grabbable.count) 个点）")
    pts = pts.filter { sh.resizeEdge(at: $0) == nil }
    let reps: [(NSWindow, NSBitmapImageRep)] = wins.compactMap { w in
        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return (w, rep)
    }
    let shadows = wins.flatMap(shadowExtents)
    let hit = pts.filter { panel.contains($0) || panel.cardHit(at: $0) != nil }
    let opaque = pts.filter { p in reps.contains { contentAlpha($0.0, $0.1, p) > 0 } }
    let shaded = pts.filter { p in shadows.contains { $0.contains(p) } }
    check(wins.allSatisfy { $0.hasShadow && !$0.isOpaque }, "\(what)：窗口服务器按内容画阴影（透明窗口 + hasShadow）")
    check(!glass.isEmpty && glass.allSatisfy { !$0.drawsDropShadow }, "\(what)：\(glass.count) 个块里都不画阴影（只留确认卡的琥珀光晕）")
    check(pts.count > 20 && hit.isEmpty, "\(what)：块外 1pt 的 \(pts.count) 个点都不算卡片（contains / cardHit）" + (hit.isEmpty ? "" : "：\(hit.prefix(3))"))
    check(opaque.isEmpty, "\(what)：这些点上窗口内容完全透明，点击穿透" + (opaque.isEmpty ? "" : "：\(opaque.prefix(3))"))
    check(shaded.isEmpty, "\(what)：也没有图层阴影画到这些点上" + (shaded.isEmpty ? "" : "：\(shaded.prefix(3))"))
}

var agent3: AgentCard!
var s3: AgentCardShell { agent3.impl }
var msgs3: [String] = []
var colBefore = CGRect.zero, railBefore = CGRect.zero
let tmpDoc = NSTemporaryDirectory() + "tapkite-demo-agenda-\(getpid()).txt"
let missingDoc = "/tmp/tapkite-demo-missing-\(getpid()).pdf"
let replyB = """
这周的事理好了：2 件等你拍板，另外 4 张是查到的和改好的。

```tapkite
{"id":"meet","type":"choice","title":"挑一个时间","icon":"com.apple.iCal","note":"你和 Hanne 都空",
 "options":[{"title":"周四 11/26 15:00–15:30","sub":"前后都没会","recommended":true,
   "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary","busy":"发送中…","done":"邀请已发出"}]},
  {"title":"周五 11/27 10:00–10:30","sub":"10:30 有站会","actions":[{"title":"发周五的邀请","do":"agent","style":"primary"}]}]}
```

```tapkite
{"id":"mia","type":"confirm","title":"转给法务","note":"Mail · 转发","kv":{"收件人":"法务","附件":"合同终稿.pdf"},
 "body":"Mia 的合同终稿，请法务看一下第 7 条。",
 "actions":[{"title":"转发","do":"agent","style":"primary","busy":"转发中…","done":"已转发"},{"title":"先不","do":"local","style":"tertiary"}]}
```

```tapkite
{"id":"evt","type":"event","title":"日历","icon":"com.apple.iCal","note":"刚刚添加",
 "event":{"title":"设计分享会","date":"2026-11-26","time":"19:30–21:00","place":"南山 LandMark Coffee"},
 "status":"已加到「个人」日历","actions":[{"title":"在日历打开","do":"open","url":"/System/Applications/Calendar.app"}]}
```

```tapkite
{"id":"budget","type":"metric","title":"超预算","note":"Q4 预算 · 6 个项目里","big":3,"unit":"项","delta":"+14%","sub":"合计多花 ¥6.2 万",
 "bars":[{"label":"官网改版","base":30,"value":35.4,"display":"+18%"},{"label":"用户调研","base":6,"value":6.5,"display":"+8%"}]}
```

```tapkite
{"id":"notes","type":"object","title":"会议纪要","note":"上周五","rows":[{"title":"设计分享会筹备","sub":"Hanne 整理"}],
 "actions":[{"title":"打开纪要","do":"open","url":"\(missingDoc)"}]}
```

```tapkite
{"id":"doc","type":"object","title":"议程","note":"3 页","rows":[{"title":"议程.txt","sub":"Hanne 发来的附件"}],
 "actions":[{"title":"打开议程","do":"open","url":"\(tmpDoc)"}]}
```
"""
let replyC = """
下周的也看了：预算按最新的数改了，分享会挪到了周五。

```tapkite
{"id":"budget","type":"metric","title":"超预算","note":"Q4 预算 · 更新","big":2,"unit":"项","delta":"+9%","sub":"合计多花 ¥4.1 万",
 "bars":[{"label":"官网改版","base":30,"value":33,"display":"+10%"}]}
```

```tapkite
{"id":"evt2","type":"event","title":"日历","icon":"com.apple.iCal","note":"改了时间",
 "event":{"title":"设计分享会","date":"2026-11-27","time":"19:00–20:30","place":"南山 LandMark Coffee"},"status":"已改到周五"}
```

```tapkite
{"id":"trip","type":"object","title":"出差","note":"下周三","rows":[{"title":"上海 · 2 天","sub":"酒店还没订"}]}
```
"""

then(0.3) {
    try? "议程".write(toFile: tmpDoc, atomically: true, encoding: .utf8)
    inOldRail = true
    agent3 = oldRail { panel.openAgentCard(question: "这周的事帮我理一下", near: CGPoint(x: vis.midX - 300, y: vis.minY + 120), agentName: "Codex", appBundleID: "com.apple.mail") }
    agent3.impl.deckEnabled = false     // 这张测卡片栏的排法（决策卡一张张排在上面）；一摞见第五张
    agent3.onCardAction = { m in msgs3.append(m); if !agent3.isRunning { agent3.setRunning(true) } }
    agent3.onFollowUp = { text in
        hiddenSent.append(agent3.hiddenContext(includeLedger: true) ?? "")
        agent3.appendUser(text)
        agent3.setRunning(true)
    }
    agent3.setRunning(true)
    stream(replyB, into: { agent3 })
}
then(streamTime(replyB) + 0.1) {
    agent3.setRunning(false)
}
then(0.45) {
    let r = s3.rail
    let texts = visibleTexts(in: r.window)
    check(r.hasHeader && r.header.superview != nil, "栏头：决策卡 + 结果卡 ≥ 3 张时出现")
    check(texts.contains("卡片 6") && texts.contains("2 件等你"), "栏头：「卡片 6 · ● 2 件等你」")
    check(r.header.segment(.pile)?.isAccessibilitySelected() == true && s3.current.railMode == nil, "4 张结果卡 ≥ 设置的 3 张：自动摞起（栏头「摞起」亮着）")
    check(r.pile.superview != nil && r.pile.card === r.view(for: "evt"), "摞起：最上面是第一张结果卡（日历）")
    check(texts.contains("摞着 1 / 4"), "最上面那张标题上面一行「摞着 1 / 4」")
    check(r.outerBlocks.contains { $0 === r.view(for: "meet") } && r.outerBlocks.contains { $0 === r.view(for: "mia") }, "决策卡不摞，照样排在上面")
    check(r.pile.drawnRect.maxY > r.pile.card!.frame.maxY + 6 && r.pile.drawnRect.width <= r.pile.bounds.width + 4,
          "后面两张一左一右错开一点，只从上面那张底下露出边和角（不往两边甩出去）")
    check(r.view(for: "evt")?.collapsible == false && r.view(for: "meet")?.collapsible == true, "摞里那张不能单独收起，决策卡能")
    check(s3.current.states["notes"]?.missing == ["a0"], "要打开的文件不在了：画卡片时就标好（会议纪要）")
    check(!hasButton("上一张", in: r.window) || !r.pileHeader.prevTap.enabled, "第一张：‹ 不能按")
    snapshotPair(s3, "2b_pile")
    clickThroughChecks(s3, "摞起")
    check(press("下一张", in: r.window), "按 ›（下一张）")
}
then(0.45) {
    check(s3.rail.pile.card === s3.rail.view(for: "budget") && s3.current.pileTop == "budget", "翻到第 2 张（超预算）")
    check(visibleTexts(in: s3.rail.window).contains("摞着 2 / 4"), "摞着 2 / 4")
    check(press("第 4 张", in: s3.rail.window), "点第 4 个小圆点")
}
then(0.45) {
    check(s3.rail.pile.card === s3.rail.view(for: "doc"), "直接翻到第 4 张（议程）")
    check(!s3.rail.pileHeader.nextTap.enabled && s3.rail.pileHeader.prevTap.enabled, "最后一张：› 不能按、‹ 能按")
    check(s3.current.states["doc"]?.missing.isEmpty == true, "议程文件还在：按钮照常")
    try? FileManager.default.removeItem(atPath: tmpDoc)       // 文件被删了：按下时再查一次
    opened.removeAll()
    check(press("打开议程", in: s3.rail.window), "按下「打开议程」")
}
then(0.35) {
    check(s3.current.states["doc"]?.missing == ["a0"] && visibleTexts(in: s3.rail.window).contains("找不到了"), "按下时文件已经不在：按钮写「找不到了」")
    check(!press("打开议程", in: s3.rail.window), "「找不到了」不能再按")
    check(opened.allSatisfy { if case .missing = $0 { return true }; return false }, "不在的文件没去打开")
    check(press("上一张", in: s3.rail.window), "按 ‹（上一张）")
}
then(0.45) {
    check(s3.rail.pile.card === s3.rail.view(for: "notes") && visibleTexts(in: s3.rail.window).contains("找不到了"), "翻回第 3 张：会议纪要的「打开纪要」也是「找不到了」")
    check(press("收起", in: s3.rail.window), "栏头点「收起」")
}
then(0.45) {
    let r = s3.rail
    check(s3.current.railMode == .rows && r.header.segment(.rows)?.isAccessibilitySelected() == true, "换成「收起」")
    check(["evt", "budget", "notes", "doc"].allSatisfy { r.view(for: $0)?.mode == .collapsed && r.view(for: $0)?.superview != nil }, "收起：4 张结果卡都只留标题那行")
    check(r.view(for: "meet")?.mode == .full && r.view(for: "mia")?.mode == .full, "收起：决策卡照样开着")
    r.view(for: "budget")?.onToggleCollapse?()          // 点那一行
}
then(0.45) {
    let r = s3.rail
    check(r.view(for: "budget")?.mode == .full && s3.current.states["budget"]?.expanded == true && r.view(for: "evt")?.mode == .collapsed,
          "点一行：只展开这一张")
    snapshotPair(s3, "2b_rows")
    colBefore = s3.columnFrameCG
    railBefore = s3.railFrameCG ?? .zero
    check(press("摊开", in: r.window), "栏头点「摊开」")
}
then(0.5) {
    let r = s3.rail
    let c = s3.columnFrameCG, rf = s3.railFrameCG ?? .zero
    check(r.isTwo, "摊开 4 张结果卡、屏幕够宽：往里扩成两列")
    check(r.innerBlocks.count == 4 && r.innerBlocks.allSatisfy { ($0 as? AICardView)?.width == 340 }, "里面那列 340pt，放 4 张结果卡（每张还能单独收起）")
    check(visibleTexts(in: r.window).contains("4 张结果卡摊在左边") && r.outerBlocks.contains { $0 === r.spread }, "外面那列：「4 张结果卡摊在左边 · 收成一摞」")
    check(r.outerBlocks.contains { $0 === r.view(for: "meet") } && r.outerBlocks.contains { $0 === r.view(for: "mia") }, "外面那列留着决策卡")
    check(r.header.segment(.list)?.isAccessibilitySelected() == true && s3.current.states.values.allSatisfy { !$0.collapsed }, "摊开：栏头「摊开」亮着、每张都展开")
    check(abs(rf.width - 728) < 0.5, "两列总宽 728pt（380 + 8 + 340）")
    // 中间一列往外让，最多让到屏幕边（留 12pt）；让不够的那点卡片栏往外挪（屏幕窄、卡片靠左时）
    let colShift = min(348, max(0, colBefore.minX - (vis.minX + 12)))
    check(abs(rf.maxX - (railBefore.maxX + 348 - colShift)) < 0.5, "卡片栏外沿不动（让不够才往外挪 \(Int(348 - colShift))：\(Int(rf.maxX)) / \(Int(railBefore.maxX))）")
    check(abs(c.minX - (colBefore.minX - colShift)) < 0.5, "中间一列往外让出 \(Int(colShift))pt（\(Int(colBefore.minX)) → \(Int(c.minX))）")
    if let v = r.view(for: "budget"), let w = v.window {
        let b = ScreenGeometry.toCG(w.convertToScreen(v.convert(v.bounds, to: nil)))
        check(panel.contains(CGPoint(x: b.midX, y: b.midY)) && r.blockRectsCG().contains { $0.contains(CGPoint(x: b.midX, y: b.minY + 10)) }, "里面那列的卡也算卡片（命中）")
    }
    snapshotPair(s3, "2b_two_columns")
    clickThroughChecks(s3, "两列")
}
then(0.1) {
    check(press("收成一摞", in: s3.rail.window), "点「收成一摞」")
}
then(0.5) {
    check(!s3.rail.isTwo && s3.rail.pile.superview != nil && s3.current.railMode == .pile, "收回一列、摞成一摞")
    check(abs(s3.columnFrameCG.minX - colBefore.minX) < 0.5, "收回一列：中间一列回到原来的位置（\(Int(s3.columnFrameCG.minX))）")
    check(press("摞着第 1 张，共 4 张；摊开看全部", in: s3.rail.window) || press("摞着第 2 张，共 4 张；摊开看全部", in: s3.rail.window)
          || press("摞着第 3 张，共 4 张；摊开看全部", in: s3.rail.window) || press("摞着第 4 张，共 4 张；摊开看全部", in: s3.rail.window), "点「摞着 i / 4 ⌄」= 摊开")
}
then(0.5) {
    check(s3.rail.isTwo, "又是两列")
    // 两列时拖一下：收回一列时留在拖到的地方
    let pill = ScreenGeometry.toCG(s3.window.convertToScreen(s3.pill.convert(s3.pill.bounds, to: nil)))
    let p = CGPoint(x: pill.midX, y: pill.midY)
    s3.touchDragBegan(at: p)
    s3.touchDragMoved(to: CGPoint(x: p.x + 30, y: p.y + 20))
    s3.touchDragEnded()
    check(press("收成一摞", in: s3.rail.window), "拖过以后「收成一摞」")
}
then(0.5) {
    check(!s3.rail.isTwo && abs(s3.columnFrameCG.minX - colBefore.minX) > 1, "两列时拖过：收回一列时不回原处")
    // 拍掉一张决策卡（转给法务），再接着问
    check(press("转发", in: s3.rail.window), "按下确认卡的「转发」")
}
then(0.2) {
    check(msgs3.last?.contains("转给法务") == true, "交回 Agent 的隐藏消息")
    agent3.setMessage("已转给法务。\n```tapkite\n{\"op\":\"status\",\"id\":\"mia\",\"ok\":true,\"line\":\"已转给法务\"}\n```\n")   // 照说明回报（不然会自动重试）
    agent3.setRunning(false)
}
then(0.6) {
    check(s3.rail.usedOrder.contains("mia"), "转给法务进了「用过的」")
    let f = s3.capsule.field
    f.stringValue = "下周的也看看"
    f.sendAction(f.action, to: f.target)
}
then(0.45) {
    let r0 = s3.rounds[0], r1 = s3.current
    check(s3.rounds.count == 3, "接着问 → 新一轮（没在跑时点的「转发」自己另开过一轮）")
    check(r1.carried == ["meet", "evt", "budget", "notes", "doc"], "带上没拍的决策卡和还在栏里的结果卡（\(r1.carried)）")
    check(r1.carried.allSatisfy { r1.states[$0] === r0.states[$0] }, "带过来的卡状态是同一个对象")
    check(!r1.carried.contains("mia") && !s3.rail.usedOrder.contains("mia"), "用过的决策卡和「用过的」那几行留在上一轮")
    check(s3.rail.view(for: "meet")?.previousRound == true && s3.rail.pile.card?.previousRound == true, "带过来的卡标「上一轮 · 」")
    if case .pile = s3.railModel().layout { check(s3.rail.pile.superview != nil, "带过来的 4 张结果卡照样摞着") } else { check(false, "带过来的 4 张结果卡照样摞着") }
    check(hiddenSent.last?.contains("mia") == true, "接着问的账本里报了刚拍的那张（转给法务）")
    stream(replyC, into: { agent3 })
}
then(streamTime(replyC) + 0.1) {
    agent3.setRunning(false)
}
then(0.45) {
    let r0 = s3.rounds[0], r1 = s3.current
    let m = s3.railModel()
    check(r1.order == ["budget", "evt2", "trip"] && r1.carried == ["meet", "notes", "doc"], "新一轮报了同 id（超预算）、同标题（日历）的：换掉带过来的（\(r1.order) / \(r1.carried)）")
    check(r1.states["budget"] !== r0.states["budget"] && r1.cards["evt"] == nil, "换上来的是新卡（新的状态），旧的日历不在栏里了")
    check(m.results.map(\.id) == ["budget", "evt2", "trip", "notes", "doc"], "结果卡：这一轮的在前，带过来的在后，一起摞（\(m.results.map(\.id))）")
    check(m.top.map(\.id) == ["meet"] && m.top[0].previousRound && !m.results[0].previousRound && m.results[3].previousRound, "带过来的决策卡排在决策卡里；只有带过来的标「上一轮」")
    snapshotPair(s3, "2b_carried_round")
    check(press("发邀请给 Hanne", in: s3.rail.window), "带过来的选项卡：按钮照样能按")
}
then(0.2) {
    check(msgs3.last?.hasPrefix("【卡片操作】") == true && msgs3.last?.contains("挑一个时间") == true, "带过来的卡：交回 Agent 的隐藏消息照常（按 id 找到卡）")
    let h = agent3.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("meet"), "带过来的卡也进账本（\(h.prefix(60))…）")
    agent3.setMessage("```tapkite\n{\"op\":\"status\",\"id\":\"meet\",\"ok\":true,\"line\":\"约了 周四 15:00\"}\n```\n")
    agent3.setRunning(false)
}
then(0.6) {
    check(s3.rail.usedOrder.contains("meet"), "带过来的决策卡拍了：进这一轮的「用过的」")
    check(press("关闭", in: s3.window), "关闭第三张")
}
then(0.4) {
    check(!panel.hasVisibleCard, "都收起了")
    inOldRail = false
}
// ---- 同样的内容放进卡片夹：清单先后、第一张等你拍板的自己点开、点击穿透、找不到了、没在跑时点按钮另开一轮、跨轮带卡、同 id / 同标题换掉 ----
then(0.3) {
    try? "议程".write(toFile: tmpDoc, atomically: true, encoding: .utf8)
    msgs3 = []
    hiddenSent = []
    opened.removeAll()
    agent3 = panel.openAgentCard(question: "这周的事帮我理一下", near: CGPoint(x: vis.midX - 300, y: vis.minY + 120), agentName: "Codex", appBundleID: "com.apple.mail")
    agent3.onCardAction = { m in msgs3.append(m); if !agent3.isRunning { agent3.setRunning(true) } }
    agent3.onFollowUp = { text in
        hiddenSent.append(agent3.hiddenContext(includeLedger: true) ?? "")
        agent3.appendUser(text)
        agent3.setRunning(true)
    }
    agent3.setRunning(true)
    stream(replyB, into: { agent3 })
}
then(streamTime(replyB) + 0.1) {
    agent3.setRunning(false)
}
then(0.45) {
    let f = s3.rail.folder
    check(nowRows(s3) == ["meet", "mia", "evt", "budget", "notes", "doc"], "清单「现状」：等你拍板的 2 件在前，再是 4 张结果卡（\(nowRows(s3))）")
    check(["meet", "mia"].allSatisfy { place($0, s3) == .waiting } && ["evt", "budget", "notes", "doc"].allSatisfy { place($0, s3) == .now }, "决策卡算等你拍板，结果卡不算")
    check(s3.undecidedCount == 2 && f.list.count(.now) == 6 && f.list.showsTabs, "还没拍的 2 件；「现状」那格写 6")
    check(f.readingID == "meet" && s3.rail.view(for: "meet")?.mode == .full && s3.rail.view(for: "mia") == nil, "第一张等你拍板的自己点开，阅读区里只放这一张")
    snapshotPair(s3, "2b_folder")
    clickThroughChecks(s3, "卡片夹")
    check(openRow("notes", s3), "点开「会议纪要」")
}
then(0.3) {
    check(s3.current.states["notes"]?.missing == ["a0"] && visibleTexts(in: s3.rail.window).contains("找不到了"), "要打开的文件不在了：按钮写「找不到了」")
    check(openRow("doc", s3), "点开「议程」")
}
then(0.3) {
    check(s3.current.states["doc"]?.missing.isEmpty == true, "议程文件还在：按钮照常")
    try? FileManager.default.removeItem(atPath: tmpDoc)       // 文件被删了：按下时再查一次
    opened.removeAll()
    check(press("打开议程", in: s3.rail.window), "按下「打开议程」")
}
then(0.35) {
    check(s3.current.states["doc"]?.missing == ["a0"] && visibleTexts(in: s3.rail.window).contains("找不到了"), "按下时文件已经不在：按钮写「找不到了」")
    check(!press("打开议程", in: s3.rail.window), "「找不到了」不能再按")
    check(opened.allSatisfy { if case .missing = $0 { return true }; return false }, "不在的文件没去打开")
    // 拍掉一张决策卡（转给法务），再接着问
    check(pressOn("mia", "转发", s3), "点开确认卡，按下「转发」")
}
then(0.2) {
    check(msgs3.last?.contains("转给法务") == true, "交回 Agent 的隐藏消息")
    check(s3.rounds.count == 2 && s3.current.question.contains("转给法务") && s3.current.question.contains("转发"), "没在跑时点的：马上另开一轮（\(s3.current.question)）")
    check(Set(s3.current.carried) == ["meet", "mia", "evt", "budget", "notes", "doc"] && s3.current.carried.allSatisfy { s3.current.states[$0] === s3.rounds[0].states[$0] },
          "点按钮开的一轮：全部带过去，状态是同一个对象（\(s3.current.carried)）")
    check(marks("mia", s3).contains(.working("在办")) && place("mia", s3) == .waiting, "交回 Agent 在办：留在「现状」，标「在办」")
    agent3.setMessage("已转给法务。\n```tapkite\n{\"op\":\"status\",\"id\":\"mia\",\"ok\":true,\"line\":\"已转给法务\"}\n```\n")   // 照说明回报（不然会自动重试）
    agent3.setRunning(false)
}
then(0.6) {
    check(place("mia", s3) == .decided && folderRow("mia", s3)?.gistText.contains("已转给法务") == true, "回报了：挪到「已完成 · 你拍板的」，写着回报那句（\(folderRow("mia", s3)?.gistText ?? "-")）")
    let f = s3.capsule.field
    f.stringValue = "下周的也看看"
    f.sendAction(f.action, to: f.target)
}
then(0.45) {
    let r0 = s3.rounds[0], r1 = s3.current
    check(s3.rounds.count == 3, "接着问 → 新一轮")
    check(r1.carried == ["meet", "evt", "budget", "notes", "doc"], "带上没拍的决策卡和还在栏里的结果卡（\(r1.carried)）")
    check(r1.carried.allSatisfy { r1.states[$0] === r0.states[$0] }, "带过来的卡状态是同一个对象")
    check(!r1.carried.contains("mia") && place("mia", s3) == .decided, "用过的决策卡不带，清单「已完成」里还查得到")
    check(["evt", "budget", "notes", "doc"].allSatisfy { isEarlier($0, s3) == true }, "带过来的归在「之前几轮」")
    check(openRow("evt", s3) && s3.rail.view(for: "evt")?.previousRound == true, "点开带过来的：标「上一轮 · 」")
    check(hiddenSent.last?.contains("mia") == true, "接着问的账本里报了刚拍的那张（转给法务）")
    stream(replyC, into: { agent3 })
}
then(streamTime(replyC) + 0.1) {
    agent3.setRunning(false)
}
then(0.45) {
    let r0 = s3.rounds[0], r1 = s3.current
    check(r1.order == ["budget", "evt2", "trip"] && r1.carried == ["meet", "notes", "doc"], "新一轮报了同 id（超预算）、同标题（日历）的：换掉带过来的（\(r1.order) / \(r1.carried)）")
    check(r1.states["budget"] !== r0.states["budget"] && r1.cards["evt"] == nil && place("evt", s3) == nil, "换上来的是新卡（新的状态），旧的日历不在清单里了")
    check(nowRows(s3) == ["meet", "budget", "evt2", "trip", "notes", "doc"], "清单：等你拍板的、这一轮的、之前几轮的（\(nowRows(s3))）")
    check(["budget", "evt2", "trip"].allSatisfy { isEarlier($0, s3) == false } && ["meet", "notes", "doc"].allSatisfy { isEarlier($0, s3) == true }, "只有带过来的算「之前几轮」")
    snapshotPair(s3, "2b_folder_carried")
    check(pressOn("meet", "发邀请给 Hanne", s3), "带过来的选项卡：按钮照样能按")
}
then(0.2) {
    check(msgs3.last?.hasPrefix("【卡片操作】") == true && msgs3.last?.contains("挑一个时间") == true, "带过来的卡：交回 Agent 的隐藏消息照常（按 id 找到卡）")
    let h = agent3.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("meet"), "带过来的卡也进账本（\(h.prefix(60))…）")
    agent3.setMessage("```tapkite\n{\"op\":\"status\",\"id\":\"meet\",\"ok\":true,\"line\":\"约了 周四 15:00\"}\n```\n")
    agent3.setRunning(false)
}
then(0.6) {
    check(place("meet", s3) == .decided && s3.undecidedCount == 0, "带过来的决策卡拍了：进「已完成 · 你拍板的」，没有等你的了")
    check(press("关闭", in: s3.window), "关闭")
}
then(0.4) { check(!panel.hasVisibleCard, "都收起了") }

// ================= 边做边报（3a）：进度和结论分开、看过、按 id 更新 / 撤回、新到 / 更新了、计划小块、账本 =================

// ---- 纯逻辑：改了啥（按显示的字段比） ----
do {
    var a = AICard(id: "wx", type: .metric, title: "上海天气")
    a.note = "周三 11/26"; a.big = "12–17"; a.unit = "°C"; a.sub = "小雨"
    var b = a
    b.big = "11–15"; b.sub = "中雨 · 傍晚雷阵雨"
    let ch = b.changes(from: a)
    check(ch.count == 2 && ch[0].old == "12–17°C" && ch[0].new == "11–15°C" && ch[1].new == "中雨 · 傍晚雷阵雨", "改了啥：大数字、说明（\(ch.map { "\($0.old)→\($0.new)" })）")
    var e1 = AICard(id: "e", type: .event, title: "日历")
    e1.event = AICardEvent(title: "周会", month: "11月", day: "26", weekday: "周三", time: "10:00–11:00", place: "线上")
    var e2 = e1
    e2.event = AICardEvent(title: "周会", month: "11月", day: "27", weekday: "周四", time: "10:00–11:00", place: "3 楼")
    let ce = e2.changes(from: e1)
    check(ce.map(\.key) == ["日期", "地点"] && ce[0].old == "11月26日 周三" && ce[0].new == "11月27日 周四", "改了啥：日程的日期、地点（\(ce.map { "\($0.key):\($0.old)→\($0.new)" })）")
    var o1 = AICard(id: "fl", type: .choice, title: "去程航班")
    o1.options = [AICardOption(title: "MU5137 · 07:30", sub: "¥820"), AICardOption(title: "CA1857 · 08:30", sub: "¥760")]
    var o2 = o1
    o2.options[0].title = "MU5137 · 08:15"
    o2.options.removeLast()
    o2.kv = [AICardKV(key: "提醒", value: "改签免费")]
    let co = o2.changes(from: o1)
    check(co.count == 3 && co[0].new == "MU5137 · 08:15" && co[1].new == "（去掉了）" && co[2].new == "提醒：改签免费", "改了啥：选项标题、去掉的选项、加上的键值（\(co.map { "\($0.key):\($0.new)" })）")
    var r1 = AICard(id: "r", type: .object, title: "草稿")
    r1.actions = [AICardAction(title: "发送", kind: .agent)]
    var r2 = r1
    r2.actions[0].title = "现在发"
    check(r2.changes(from: r1).map(\.new) == ["按钮或细节有变化"] && r1.changes(from: r1).isEmpty, "改了啥：只改了按钮 → 一行「内容有变化」；没变 → 空")
    let st = AICardState()
    st.arrivedLive = true
    check(st.isUnseen && st.markSeen() && !st.isUnseen && !st.markSeen(), "蓝点：跑着时到的、没看过；看过就没了（markSeen 只记一次）")
    st.version = 2
    check(st.isUnseen, "更新过、新版还没看：蓝点又出来")
    let quiet = AICardState()
    check(!quiet.isUnseen, "不是跑着时到的（回放）：不带蓝点")
    st.pendingCard = AICard(id: "x", type: .object, title: "x")
    check(AICardLedger.describe(AICard(id: "x", type: .object, title: "x"), st).hasSuffix("（新版还没换上：用户正在看旧的）"), "账本：新版挂着没换 → 后面说一句")
    st.pendingCard = nil
    st.dropped = "不用了"; st.removed = true
    check(AICardLedger.describe(AICard(id: "x", type: .object, title: "x"), st) == "撤回了（用户没看过）", "账本：没看过就撤回的 → 撤回了（用户没看过）")
    check(AgentCardShell.lastSentence("我查一下明天两地的天气。\n\n先看上海：") == "先看上海：" && AgentCardShell.lastSentence("好。我查一下。") == "我查一下。", "最后一句")
}

var agent4: AgentCard!
var s4: AgentCardShell { agent4.impl }
var msgs4: [String] = []
var hidden4: [String] = []
var buf4 = ""
func say4(_ more: String) { buf4 += more; agent4.setMessage(buf4) }
func newSeg4() { buf4 = "" }
func block(_ json: String) -> String { "\n```tapkite\n" + json + "\n```\n" }
func v4(_ id: String) -> AICardView? { s4.rail.view(for: id) }
func st4(_ id: String) -> AICardState? { s4.current.states[id] }
func chip4(_ title: String) -> AgentProcessModel.Chip? { s4.process.chipLooks.first { $0.title == title } }
func clip4() -> NSClipView { s4.rail.outerScroll.contentView }
/// 窗口里（窗口坐标）某个视图的中心
func center(_ v: NSView) -> NSPoint { let r = v.convert(v.bounds, to: nil); return NSPoint(x: r.midX, y: r.midY) }
/// 真的鼠标点一下（按下 + 松开，走窗口的事件分发，和随航转过来的一样）
func mouseClick(_ w: NSWindow, at p: NSPoint) {
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) {
            w.sendEvent(e)
        }
    }
}
func buttonView(_ label: String, in w: NSWindow) -> NSView? {
    guard let root = w.contentView else { return nil }
    return allViews(root).first { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityRole() == .button && $0.accessibilityLabel() == label }
}
/// 指针进出某张卡（tracking area 的进出事件）
func hover4(_ id: String, _ inside: Bool) {
    guard let v = v4(id), let w = v.window,
          let e = NSEvent.enterExitEvent(with: inside ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
    if inside { v.mouseEntered(with: e) } else { v.mouseExited(with: e) }
}
/// 用户滚卡片栏：滚动区收到一个滚动事件（随航转来的滚动也是这样到的）；y 给了就先滚到那儿（像滚了一段）
func userScroll4(to y: CGFloat? = nil, delta: Int32 = 0) {
    let sv = s4.rail.outerScroll
    if let y {
        let maxY = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
        sv.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
        sv.reflectScrolledClipView(sv.contentView)
    }
    if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0), let e = NSEvent(cgEvent: cg) {
        sv.scrollWheel(with: e)
    }
}
/// 卡片栏程序滚到某处（不算你滚的）
func quietScroll4(to y: CGFloat) {
    let sv = s4.rail.outerScroll
    let maxY = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
    sv.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
    sv.reflectScrolledClipView(sv.contentView)
}

let PLAN4 = #"{"op":"plan","tasks":[{"id":"wx","title":"看天气"},{"id":"fl","title":"订机票"},{"id":"cal","title":"查日历"},{"id":"ht","title":"订酒店"}]}"#
func WX(_ big: String, _ sub: String) -> String { #"{"id":"wx","type":"metric","title":"上海天气","icon":"cloud.rain","note":"周三 11/26","big":"\#(big)","unit":"°C","sub":"\#(sub)"}"# }
func FL(_ t: String) -> String {
    #"{"id":"fl","type":"choice","title":"去程航班","icon":"airplane","note":"周三 · 深圳 → 上海","options":[{"title":"MU5137 · \#(t) 虹桥","sub":"¥820 · 落地打车 40 分钟","recommended":true,"preview":{"到客户":"10:30 前"},"actions":[{"title":"订这班","do":"agent","style":"primary","say":"订 MU5137","busy":"出票中…","done":"已出票"}]},{"title":"CA1857 · 08:30 → 10:50 浦东","sub":"¥760 · 会迟到","actions":[{"title":"订 CA1857","do":"agent","style":"primary","done":"已出票"}]},{"title":"FM9311 · 06:50 → 09:05 虹桥","sub":"¥690 · 要 5 点起","actions":[{"title":"订 FM9311","do":"agent","style":"primary","done":"已出票"}]}]}"#
}
func CAL(_ when: String, title: String = "周三的周会和行程撞了") -> String {
    #"{"id":"cal","type":"confirm","title":"\#(title)","note":"日历 · 周三 10:00","kv":{"周会":"周三 10:00–11:00 · 线上","建议":"\#(when)"},"actions":[{"title":"挪过去","do":"agent","style":"primary","say":"把周会挪过去","busy":"挪动中…","done":"已挪好"},{"title":"我在车上线上开","do":"local","style":"tertiary"}]}"#
}
func HT(_ price: String) -> String {
    #"{"id":"ht","type":"choice","title":"酒店 · 周三住一晚","note":"离客户近的","options":[{"title":"陆家嘴万怡 · \#(price)","sub":"走路 5 分钟到客户","recommended":true,"actions":[{"title":"订这家","do":"agent","style":"primary","say":"订陆家嘴万怡","busy":"预订中…","done":"已预订"}]},{"title":"全季 · 浦东南路 · ¥420","sub":"地铁 2 站","actions":[{"title":"订全季","do":"agent","style":"primary","done":"已预订"}]}]}"#
}
func NOTE(_ id: String, _ title: String, _ row: String) -> String { #"{"id":"\#(id)","type":"object","title":"\#(title)","need":true,"rows":[{"title":"\#(row)","sub":"顺手记一下"}]}"# }
func RES(_ id: String, _ title: String, _ row: String) -> String { #"{"id":"\#(id)","type":"object","title":"\#(title)","rows":[{"title":"\#(row)","sub":"查到的"}]}"# }
var reveals0 = 0
var clipY0: CGFloat = 0

then(0.3) {
    // 卡片放低一点：卡片栏能用的高度小，好滚
    inOldRail = true
    agent4 = oldRail { panel.openAgentCard(question: "帮我安排下周三去上海见客户", near: CGPoint(x: vis.midX - 240, y: vis.maxY - 470), agentName: "Codex", appBundleID: "com.apple.mail") }
    s4.timing.retries = []              // 这张不测自动重试（没成功就直接标琥珀）；自动重试见第五、六张
    agent4.onCardAction = { m in msgs4.append(m); if !agent4.isRunning { agent4.setRunning(true) } }
    agent4.onFollowUp = { text in
        hidden4.append(agent4.hiddenContext(includeLedger: true) ?? "")
        agent4.appendUser(text)
        agent4.setRunning(true)
    }
    agent4.setRunning(true)
    say4(block(PLAN4))
}
then(0.2) {
    check(s4.process.chipLooks.map(\.title) == ["看天气", "订机票", "查日历", "订酒店"] && s4.process.chipLooks.allSatisfy { $0.state == .todo && !$0.unseen }, "计划：4 件都是「还没做」")
    // Agent 动手前先说一句，再调工具：这句是过程，不是结论
    say4("我查一下明天两地的天气。")
}
then(0.15) {
    check(!s4.conclusion.isHidden, "工具调用之前：先当结论流出来")
    agent4.upsertTool(id: "w1", title: "搜索：上海 周三 天气", kind: .search, status: "in_progress", detail: nil)
}
then(0.15) {
    check(s4.conclusion.isHidden && s4.current.conclusion.isEmpty, "工具调用开始：之前那句挪进过程，结论空着")
    check(s4.process.currentSub == "我查一下明天两地的天气。", "过程块灰字：Agent 动手前说的最后一句（\(s4.process.currentSub)）")
    check(s4.current.steps.contains { ($0 as? AgentNoteView)?.style == .progress && ($0 as? AgentNoteView)?.text == "我查一下明天两地的天气。" }, "展开每一步：那句记在工具前面")
    agent4.upsertTool(id: "w1", title: "搜索：上海 周三 天气", kind: .search, status: "completed", detail: nil)
    say4(block(WX("12–17", "小雨")))
}
then(0.4) {
    check(s4.rail.window.isVisible && v4("wx") != nil, "天气卡长出来")
    check(v4("wx")?.showsUnseenDot == true && st4("wx")?.arrivedLive == true, "跑着时到的：左上角蓝点")
    check(chip4("看天气")?.state == .done && chip4("看天气")?.unseen == true, "计划：看天气 ✓ + 蓝点")
    check(s4.conclusion.isHidden, "工具之后还没写字：结论还空着")
    // 真的点一下天气卡（卡片正文上，不在标题那行）
    guard let v = v4("wx"), let w = v.window else { return }
    let r = v.convert(v.bounds, to: nil)
    mouseClick(w, at: NSPoint(x: r.midX, y: r.minY + 30))
}
then(0.3) {
    check(st4("wx")?.seenVersion == 1 && v4("wx")?.showsUnseenDot == false, "点了一下 = 看过：蓝点没了")
    check(chip4("看天气")?.unseen == false, "计划小块的蓝点也没了")
    // 插话：新的一段，回复写在插话那行，不当结论
    agent4.interject("酒店离客户近一点", steering: true)
    newSeg4()
    say4("好，酒店只找陆家嘴附近的。")
    agent4.upsertTool(id: "w2", title: "搜索：深圳 → 上海 航班", kind: .search, status: "in_progress", detail: nil)
}
then(0.2) {
    let texts = visibleTexts(in: s4.window)
    check(texts.contains("好，酒店只找陆家嘴附近的。"), "插话：回复写在插话那行下面")
    check(s4.conclusion.isHidden, "插话那段工具前的话也不进结论")
    check(s4.process.currentSub == "做完一件报一件，不用等全部做完", "灰字不重复插话的回复（\(s4.process.currentSub)）")
}
then(1.3) {
    reveals0 = s4.revealLog.count
    // 隔了 1.5 秒以上，一阵来了好几张（决策卡）：一起长出来，只滚一次
    agent4.upsertTool(id: "w2", title: "搜索：深圳 → 上海 航班", kind: .search, status: "completed", detail: nil)
    say4(block(FL("07:30 → 09:45")) + block(CAL("挪到周四 10:00")) + block(HT("¥680")))
    say4(block(NOTE("n1", "会议室", "3 楼 A 会议室")) + block(NOTE("n2", "接机", "司机 8 点在 T2")) + block(NOTE("n3", "名片", "带 20 张")))
}
then(0.5) {
    let r = s4.rail
    check(r.orderedIDs == ["fl", "cal", "ht", "n1", "n2", "n3", "wx"], "决策卡按到的先后在上面，结果卡在下面（\(r.orderedIDs)）")
    check(s4.revealLog.count == reveals0 + 1 && s4.revealLog.last == "fl", "1.5 秒内来了 6 张：只滚一次（到第一张）（\(s4.revealLog.suffix(3))）")
    check(["fl", "cal", "ht", "n1"].allSatisfy { v4($0)?.showsUnseenDot == true }, "新到的都带蓝点")
    check(chip4("订机票")?.state == .wait && chip4("订机票")?.unseen == true && chip4("订酒店")?.state == .wait, "计划：订机票 / 订酒店 琥珀点（等你拍板）+ 蓝点")
    let doc = r.outerScroll.documentView?.frame.height ?? 0
    check(doc > r.outerScroll.contentView.bounds.height + 200, "卡片栏放不下，能滚（\(Int(doc)) / \(Int(r.outerScroll.contentView.bounds.height))）")
    check(s4.isOnScreen("fl") && !s4.isOnScreen("wx"), "第一张露在眼前，天气卡被挤到下面看不见")
    check(st4("fl")?.seenVersion == 0, "只是摆在眼前、你没动：不算看过")
    snapshotPair(s4, "3a_live_arrived")
    // 看过的天气卡滚在外面时更新了：原地换掉，底边记一条「更新了 1 张」，箭头朝下
    say4(block(WX("11–15", "中雨 · 傍晚雷阵雨")))
}
then(0.4) {
    let st = st4("wx")
    check(st?.version == 2 && st?.changes.count == 2 && v4("wx")?.card?.big == "11–15", "看过的卡更新：原地换掉，版本 2，记下改了啥")
    check(s4.notices.map(\.id) == ["wx"] && s4.rail.notice.shownText == "更新了 1 张 · 上海天气" && s4.rail.notice.model?.up == false,
          "滚在外面：底边一条「更新了 1 张 · 上海天气」，箭头朝下（\(s4.rail.notice.shownText)）")
    check(!s4.flashLog.contains("wx"), "还没露出来：先不亮")
    check(v4("wx")?.showsUnseenDot == true, "新版还没看：蓝点又出来")
    snapshotPair(s4, "3a_live_updated_chip")
    check(press("更新了 1 张 · 上海天气", in: s4.rail.window), "点底边那条")
}
then(0.6) {
    check(s4.isOnScreen("wx") && s4.flashLog.contains("wx"), "滚过去，露出来亮一下")
    check(st4("wx")?.seenVersion == 2 && s4.notices.isEmpty && !s4.rail.hasNotice, "点了那条 = 看过新版；那条收起")
    check(hasButton("刚更新 · 改了啥", in: s4.rail.window), "标题旁「刚更新 · 改了啥」")
    check(press("刚更新 · 改了啥", in: s4.rail.window), "点「改了啥」")
}
then(0.3) {
    let t = visibleTexts(in: s4.rail.window)
    check(t.contains { $0.contains("12–17°C") && $0.contains("11–15°C") && $0.contains("中雨 · 傍晚雷阵雨") }, "展开：旧值划掉 → 新值")
    snapshotPair(s4, "3a_live_changes_open")
    // 以前的几版：右下角「‹ 第 2 / 2 版 · 更新于 刚刚 ›」，‹ 翻回去看第 1 版（只读）
    check(st4("wx")?.history.count == 1 && st4("wx")?.history.first?.card.big != "11–15", "更新前那一版记下来了")
    check(t.contains { $0.hasPrefix("第 2 / 2 版") }, "右下角写着第几版")
    guard let wx = v4("wx") else { check(false, "找到天气卡"); return }
    check(pressIn("上一版", wx), "点 ‹ 看上一版")
}
then(0.3) {
    guard let wx = v4("wx") else { return }
    let t = allViews(wx).compactMap { $0.accessibilityValue() as? String }
    check(t.contains { $0.hasPrefix("在看第 1 / 2 版") } && hasButtonIn("回到最新", wx), "翻到第 1 版：顶上一条「在看第 1 / 2 版 · 回到最新」")
    check(t.contains { $0.hasPrefix("第 1 / 2 版") }, "右下角跟着写第 1 版")
    check(wx.card?.big == "11–15" && st4("wx")?.version == 2 && st4("wx")?.changes.count == 2, "翻版本只是看：卡片和状态还是新版")
    snapshotPair(s4, "3a_live_old_version")
    check(pressIn("回到最新", wx), "点「回到最新」")
}
then(0.3) {
    guard let wx = v4("wx") else { return }
    check(!hasButtonIn("回到最新", wx) && allViews(wx).contains { ($0.accessibilityValue() as? String)?.hasPrefix("第 2 / 2 版") == true }, "回到最新：顶上那条没了，右下角回到第 2 版")
    // 摞起：新到的结果卡放到最上面；看过的那张摞在下面时更新 → 底边一条，点了翻过去
    newSeg4()
    say4(block(RES("p1", "客户地址", "陆家嘴环路 1000 号")))
}
then(1.7) {
    say4(block(RES("p2", "打车", "虹桥 → 陆家嘴 约 40 分钟")))
}
then(0.5) {
    let r = s4.rail
    check(r.pile.superview != nil && s4.current.pileTop == "p2" && r.pile.card === v4("p2"), "结果卡到 3 张自动摞起：新到的那张在最上面")
    check(press("第 2 张", in: r.window), "翻到客户地址（第 2 张）")
}
then(0.4) {
    check(st4("p1")?.seenVersion == 1, "翻到它 = 看过")
    check(press("第 1 张", in: s4.rail.window), "再翻到天气（第 1 张）")
}
then(0.4) {
    check(st4("p2")?.seenVersion == 0, "最上面那张是程序翻上来的：不算看过")
    say4(block(RES("p1", "客户地址", "陆家嘴环路 1000 号 · 21 楼")))
}
then(0.4) {
    check(st4("p1")?.version == 2 && s4.rail.notice.shownText == "更新了 1 张 · 客户地址", "看过的卡摞在下面时更新：底边一条（\(s4.rail.notice.shownText)）")
    check(press("更新了 1 张 · 客户地址", in: s4.rail.window), "点底边那条")
}
then(0.6) {
    check(s4.current.pileTop == "p1" && s4.rail.pile.card === v4("p1") && s4.flashLog.last == "p1" && st4("p1")?.seenVersion == 2, "翻到它、亮一下、看过新版")
    // 用户滚卡片栏：滚的时候露出来的算看过（先程序滚到顶上，再来一个真的滚动事件）
    quietScroll4(to: 0)
}
then(0.3) {
    check(st4("fl")?.seenVersion == 0, "滚到顶上是程序滚的：航班卡露出来也不算看过")
    userScroll4(to: nil, delta: 6)
    if clip4().bounds.minY > 1 { userScroll4(to: 0) }
}
then(0.3) {
    check(s4.rail.lastUserScroll > 0 && CACurrentMediaTime() - s4.rail.lastUserScroll < 1, "滚动区收到滚动事件：记下你在滚")
    check(clip4().bounds.minY < 1 && s4.isOnScreen("fl"), "滚到顶上：航班卡露出来")
    check(st4("fl")?.seenVersion == 1 && v4("fl")?.showsUnseenDot == false, "滑到了它 = 看过")
    check(!s4.isOnScreen("ht") && st4("ht")?.seenVersion == 0, "下面没露出来的酒店卡还是没看过")
    // 没看过、也不在眼前的更新：悄悄换
    say4(block(HT("¥640")))
}
then(0.4) {
    let st = st4("ht")
    check(st?.version == 2 && st?.changes.isEmpty == true && !s4.flashLog.contains("ht") && s4.notices.isEmpty, "没看过、不在眼前：原地悄悄换掉，不亮、不提示")
    check(chip4("订酒店")?.unseen == true && chip4("查日历")?.unseen == true && chip4("订机票")?.unseen == false, "计划小块：没看过的带蓝点")
    // 点计划里的「订酒店」：滚过去、亮一下、算看过
    check(press("订酒店", in: s4.window), "点过程块里的「订酒店」")
}
then(0.6) {
    check(s4.isOnScreen("ht") && s4.flashLog.last == "ht" && st4("ht")?.seenVersion == 2 && chip4("订酒店")?.unseen == false, "从计划小块跳过去：露出来、亮一下、看过")
    // 没看过、但正露在眼前的更新：也亮一下、标「刚更新」，回执里还是没看过
    s4.rail.reveal("cal", animated: false)
}
then(0.3) {
    check(s4.isOnScreen("cal") && st4("cal")?.seenVersion == 0, "日历卡露在眼前，没看过")
    say4(block(CAL("挪到周四 14:00")))
}
then(0.4) {
    let st = st4("cal")
    check(st?.version == 2 && st?.seenVersion == 0 && st?.changes.first?.new == "建议：挪到周四 14:00" && s4.flashLog.last == "cal" && s4.notices.isEmpty,
          "没看过但正露在眼前：亮一下、标「刚更新」，还是没看过（\(st?.changes.map(\.new) ?? [])）")
    check(AICardLedger.describe(s4.current.cards["cal"]!, st!) == "没看过", "回执里还是「没看过」")
    // 指针停在日历卡上时又更新：不在手指底下换，顶上一条「有更新 · 换上」
    hover4("cal", true)
    say4(block(CAL("挪到周五 10:00")))
}
then(0.4) {
    let st = st4("cal")
    check(st?.version == 2 && st?.pendingCard != nil && v4("cal")?.card?.kv.last?.value == "挪到周四 14:00", "在操作：先不换（还是旧的）")
    check(v4("cal")?.pendingBarText == "有更新：建议：挪到周五 10:00" && hasButton("换上", in: s4.rail.window), "顶上一条「有更新：… · 换上」（\(v4("cal")?.pendingBarText ?? "nil")）")
    check(AICardLedger.describe(s4.current.cards["cal"]!, st!).hasSuffix("（新版还没换上：用户正在看旧的）"), "账本：新版挂着")
    snapshotPair(s4, "3a_live_pending_bar")
    // 这时直接按旧版本的按钮：先换上新版、摊开改了啥，不执行
    check(press("挪过去", in: s4.rail.window), "按旧版本的「挪过去」")
}
then(0.3) {
    let st = st4("cal")
    check(st?.version == 3 && st?.pendingCard == nil && st?.recheck == true && msgs4.isEmpty, "先换上新版（版本 3），没交给 Agent")
    check(visibleTexts(in: s4.rail.window).contains { $0.hasPrefix("这张刚更新了，看一下改了啥，再按一次") && $0.contains("挪到周五 10:00") }, "改了啥摊开，请你再按一次")
    snapshotPair(s4, "3a_live_recheck")
    check(press("挪过去", in: s4.rail.window), "再按一次「挪过去」")
}
then(0.3) {
    check(msgs4.count == 1 && msgs4[0].contains("周三的周会和行程撞了") && st4("cal")?.recheck == false, "第二次才交给 Agent")
    check(chip4("查日历")?.state == .running, "计划：查日历 在办（转圈）")
    newSeg4()       // 交回 Agent：新的一段
    hover4("cal", false)
    // 指针停在酒店卡上时更新 → 点「换上」
    s4.rail.reveal("ht", animated: false)
    hover4("ht", true)
    say4(block(HT("¥620")))
}
then(0.3) {
    check(st4("ht")?.pendingCard != nil && v4("ht")?.pendingBarText?.hasPrefix("有更新：") == true, "酒店卡在操作：挂着「有更新」")
    check(press("换上", in: s4.rail.window), "点「换上」")
}
then(0.3) {
    let st = st4("ht")
    check(st?.version == 3 && st?.pendingCard == nil && st?.changes.first?.new == "陆家嘴万怡 · ¥620" && st?.seenVersion == 3 && s4.flashLog.last == "ht", "点「换上」：换上、亮一下、标「刚更新」，算看过")
    hover4("ht", false)
    // 选中了航班的一个选项（还没执行）时更新：挂着，选项收起（松手）后自动换上
    s4.rail.reveal("fl", animated: false)
    v4("fl")?.onSelectOption?(1)
    say4(block(FL("07:30 → 08:15")))
}
then(0.4) {
    check(st4("fl")?.userSelected == true && st4("fl")?.pendingCard != nil && st4("fl")?.version == 1, "点开了一个选项 = 在操作：新版挂着")
    v4("fl")?.onSelectOption?(-1)       // 收起选项 = 松手
}
then(0.6) {
    let st = st4("fl")
    check(st?.pendingCard == nil && st?.version == 2 && st?.changes.first?.new == "MU5137 · 07:30 → 08:15 虹桥" && st?.seenVersion == 1, "松手：自动换上（亮一下、刚更新），新版还没看")
    // 拍过板的卡又更新：不改历史，旧的已过时，追加一张更正卡
    say4(block(CAL("周会取消了，不用挪", title: "周会取消了")))
}
then(0.5) {
    let r = s4.current
    check(st4("cal")?.stale == true && r.cards["cal-fix"]?.replaces == "cal" && r.alias["cal"] == "cal-fix", "拍过板（在办）的卡更新 → 旧的「已过时」，追加更正卡 cal-fix")
    check(s4.rail.usedOrder.contains("cal") && s4.rail.orderedIDs.contains("cal-fix"), "旧的进「用过的」，更正卡在上面")
    check(visibleTexts(in: s4.rail.window).contains { $0.contains("后来有更正") }, "「用过的」那行：已过时 · 后来有更正")
    check(chip4("查日历")?.state == .wait && chip4("查日历")?.unseen == true, "计划小块跟着更正卡：等你拍板 + 蓝点")
    check(hasButton("挪过去", in: s4.rail.window) && visibleTexts(in: s4.rail.window).contains("更正"), "更正卡带「更正」标签")
    // 真的用鼠标点一下没看过的更正卡上的按钮：按下时记成看过，这次点击不丢
    s4.rail.reveal("cal-fix", animated: false)
}
then(0.3) {
    guard let b = buttonView("挪过去", in: s4.rail.window), let w = b.window else { check(false, "找到更正卡的按钮"); return }
    check(st4("cal-fix")?.seenVersion == 0, "更正卡还没看过")
    mouseClick(w, at: center(b))
}
then(0.3) {
    check(msgs4.count == 2 && msgs4[1].contains("周会取消了") && st4("cal-fix")?.seenVersion == 1, "鼠标点没看过的卡上的按钮：交给了 Agent，也记成看过（点击没丢）")
    newSeg4()
    // 撤回：看过的 → 收进「用过的」：撤回了 · 原因
    say4(block(#"{"op":"drop","id":"wx","why":"预报不准，等明早再看"}"#))
}
then(0.4) {
    check(st4("wx")?.dropped == "预报不准，等明早再看" && st4("wx")?.removed == false && s4.rail.usedOrder.contains("wx")
          && visibleTexts(in: s4.rail.window).contains("撤回了 上海天气 预报不准，等明早再看"), "看过的撤回 → 「用过的」里一行「撤回了 · 原因」")
    // 没看过但正露在眼前的撤回 → 也收进「用过的」，不凭空消失
    s4.rail.reveal("n1", animated: false)
}
then(0.3) {
    check(s4.isOnScreen("n1") && st4("n1")?.seenVersion == 0, "会议室卡露在眼前、没看过")
    say4(block(#"{"op":"drop","id":"n1","why":"改线上了"}"#))
}
then(0.4) {
    check(st4("n1")?.dropped == "改线上了" && st4("n1")?.removed == false && s4.rail.usedOrder.contains("n1"), "没看过但正露在眼前的撤回 → 收进「用过的」")
    // 滚到看不见接机卡的那头（程序滚的，不算你滚）
    if let f = s4.rail.blockFrame("n2") { quietScroll4(to: f.minY > 300 ? 0 : 100_000) }
}
then(0.3) {
    check(!s4.isOnScreen("n2") && st4("n2")?.seenVersion == 0, "接机卡没看过、不在眼前（在眼前：\(s4.isOnScreen("n2"))，看过 v\(st4("n2")?.seenVersion ?? -1)）")
    say4(block(#"{"op":"drop","id":"n2","why":"客户派车"}"#))
}
then(0.4) {
    check(st4("n2")?.removed == true && !s4.rail.usedOrder.contains("n2") && !s4.rail.orderedIDs.contains("n2"), "没看过、不在眼前的撤回 → 直接拿掉（「用过的」里也没有）")
    // 正在看的撤回 → 顶上「这张撤回了 · 收起」
    hover4("n3", true)
    say4(block(#"{"op":"drop","id":"n3","why":"不用带了"}"#))
}
then(0.4) {
    check(st4("n3")?.pendingDrop == "不用带了" && st4("n3")?.dropped == nil && v4("n3")?.pendingBarText == "这张撤回了：不用带了" && hasButton("收起", in: s4.rail.window),
          "正在看的撤回：顶上「这张撤回了 · 收起」")
    check(press("收起", in: s4.rail.window), "点「收起」")
}
then(0.4) {
    check(st4("n3")?.dropped == "不用带了" && s4.rail.usedOrder.contains("n3"), "收起 → 「用过的」里一行「撤回了」")
    hover4("n3", false)
    // 拍过板的撤回 → 留着，标「已过时」（Agent 另报一张说明）
    s4.rail.reveal("fl", animated: false)
    v4("fl")?.onSelectOption?(0)
}
then(0.3) {
    check(press("订这班", in: s4.rail.window), "订了航班")
}
then(0.3) {
    check(msgs4.count == 3 && st4("fl")?.isActed == true, "航班交给 Agent 在办")
    newSeg4()
    say4(block(#"{"op":"drop","id":"fl","why":"航班取消了"}"#))
}
then(0.4) {
    check(st4("fl")?.stale == true && st4("fl")?.dropped == nil && st4("fl")?.staleNote == "航班取消了" && s4.rail.usedOrder.contains("fl"), "拍过板的撤回 → 留着标「已过时」")
    check(visibleTexts(in: s4.rail.window).contains { $0.contains("航班取消了") }, "「用过的」那行写撤回的原因")
}
then(0.1) {
    // 你在翻卡片栏时新到一张：不抢滚动，底边「新到 1 条」（滚到底下，新到的决策卡排在上面看不见）
    userScroll4(to: 100_000)
    clipY0 = clip4().bounds.minY
    say4(block(NOTE("n4", "签证", "港澳通行证在抽屉里")))
}
then(0.4) {
    check(s4.notices.map(\.id) == ["n4"] && s4.rail.notice.shownText == "新到 1 条 · 要你拍板：签证" && abs(clip4().bounds.minY - clipY0) < 0.5,
          "3 秒内刚滑过：不抢滚动，底边「新到 1 条」（\(s4.rail.notice.shownText)；\(s4.notices.map(\.id))；滚动 \(clipY0) → \(clip4().bounds.minY)）")
    snapshotPair(s4, "3a_live_new_chip")
    // 自己滚到它：那条收起，它也算看过
    if let f = s4.rail.blockFrame("n4") { userScroll4(to: f.minY - 60) }
}
then(0.3) {
    check(s4.isOnScreen("n4") && s4.notices.isEmpty && !s4.rail.hasNotice && st4("n4")?.seenVersion == 1, "自己滚到它：那条收起、算看过")
    userScroll4(to: 100_000)
    say4(block(NOTE("n5", "伞", "带折叠伞")))
}
then(0.4) {
    check(s4.rail.notice.shownText == "新到 1 条 · 要你拍板：签证" || s4.rail.notice.shownText == "新到 1 条 · 要你拍板：伞", "又新到一张：底边一条（\(s4.rail.notice.shownText)）")
    check(press(s4.rail.notice.shownText, in: s4.rail.window), "点底边那条")
}
then(0.6) {
    check(s4.isOnScreen("n5") && s4.flashLog.last == "n5" && st4("n5")?.seenVersion == 1 && !s4.rail.hasNotice, "滚过去、亮一下、看过；那条收起")
    // 看过的卡收成一行时更新：底边「更新了 1 张」，点了展开那张
    v4("n5")?.onToggleCollapse?()
}
then(0.3) {
    check(st4("n5")?.collapsed == true && v4("n5")?.mode == .collapsed && st4("n5")?.seenVersion == 1, "伞那张收成一行（收起不算看过，也不改看过）")
    say4(block(NOTE("n5", "伞", "带长柄伞")))
}
then(0.4) {
    check(st4("n5")?.version == 2 && s4.rail.notice.shownText == "更新了 1 张 · 伞", "看过的卡收成一行时更新 → 底边「更新了 1 张」（\(s4.rail.notice.shownText)）")
    check(press("更新了 1 张 · 伞", in: s4.rail.window), "点底边那条")
}
then(0.6) {
    check(st4("n5")?.collapsed == false && v4("n5")?.mode == .full && s4.flashLog.last == "n5" && st4("n5")?.seenVersion == 2, "展开那张、亮一下、看过新版")
}
then(0.1) {
    // 交回 Agent 的事没办成：计划小块变琥珀 !
    s4.rail.reveal("ht", animated: false)
}
then(0.3) {
    check(press("订这家", in: s4.rail.window), "订酒店")
}
then(0.2) {
    check(chip4("订酒店")?.state == .running, "计划：订酒店 在办")
    newSeg4()
    say4(block(#"{"op":"status","id":"ht","ok":false,"line":"满房了"}"#))
}
then(0.4) {
    check(chip4("订酒店")?.state == .failed && st4("ht")?.failed == "满房了", "回报没办成 → 计划小块琥珀 !（没办成）")
    snapshotPair(s4, "3a_live_states")
    // 你刚滑过时又新到一张结果卡：到最后也没看
    userScroll4(to: 0)
    say4(block(RES("p3", "备忘", "记得带充电器")))
    // 结论：只要最后一次工具调用之后写的
    say4("酒店我再换一家试试，先核对一下日历。")
    agent4.upsertTool(id: "w9", title: "读日历：周三", kind: .read, status: "in_progress", detail: nil)
    agent4.upsertTool(id: "w9", title: "读日历：周三", kind: .read, status: "completed", detail: nil)
    say4("\n\n上海周三中雨，带伞；周会取消了。酒店满房，换一家还等你拍板。")
}
then(0.3) {
    let c = s4.current.conclusion.trimmingCharacters(in: .whitespacesAndNewlines)
    check(c == "上海周三中雨，带伞；周会取消了。酒店满房，换一家还等你拍板。", "结论只有最后一次工具调用之后写的（\(c.prefix(30))…）")
    agent4.setRunning(false)
}
then(0.4) {
    let concl = s4.conclusion.body.subviews.compactMap { $0 as? NSTextView }.first?.string ?? ""
    check(concl.contains("上海周三中雨") && !concl.contains("核对一下日历") && !concl.contains("我查一下"), "这一轮结束：结论不带过程里的话")
    snapshotPair(s4, "3a_live_done")
    let f = s4.capsule.field
    f.stringValue = "那就换一家"
    f.sendAction(f.action, to: f.target)
}
then(0.3) {
    let h = hidden4.last ?? ""
    log("  账本：\(h)")
    check(h.contains("wx「上海天气」：撤回了") && h.contains("n2「接机」：撤回了（用户没看过）") && h.contains("n1「会议室」：撤回了"), "账本：撤回的（看过的 / 没看过直接拿掉的）")
    check(h.contains("cal「周三的周会和行程撞了」：已过时") && h.contains("cal-fix「周会取消了」：点了「挪过去」") && h.contains("fl「去程航班」：已过时"), "账本：已过时、更正卡")
    check(h.contains("ht「酒店 · 周三住一晚」：点了「订这家」，没成功（满房了）"), "账本：没办成")
    check(h.contains("p1「客户地址」：看过 v2") && h.contains("p3「备忘」：没看过") && h.contains("n4「签证」：看过"), "账本：看过 v2 / 没看过 / 看过")
    check(press("关闭", in: s4.window), "关闭")
    inOldRail = false
}
// ---- 同样的过程放进卡片夹：清单上的「新 / 有新版 / 第几版 / 在办」、计划那栏、正读着的不在眼前换、按旧版按钮先换再按、更正卡、撤回的都留着 ----
func folderText4() -> [String] { visibleTexts(in: s4.rail.window) }
then(0.4) {
    msgs4 = []
    hidden4 = []
    newSeg4()
    agent4 = panel.openAgentCard(question: "帮我安排下周三去上海见客户", near: CGPoint(x: vis.midX - 240, y: vis.minY + 110), agentName: "Codex", appBundleID: "com.apple.mail")
    s4.timing.retries = []
    agent4.onCardAction = { m in msgs4.append(m); if !agent4.isRunning { agent4.setRunning(true) } }
    agent4.onFollowUp = { text in
        hidden4.append(agent4.hiddenContext(includeLedger: true) ?? "")
        agent4.appendUser(text)
        agent4.setRunning(true)
    }
    agent4.setRunning(true)
    say4(block(PLAN4))
}
then(0.3) {
    let f = s4.rail.folder
    check(f.list.tab == .plan && f.list.count(.plan) == 4 && f.list.rows.map(\.title) == ["看天气", "订机票", "查日历", "订酒店"], "只有计划：停在「计划」那栏，4 件（\(f.list.rows.map(\.title))）")
    check(f.list.rows.first?.lead == .spinner && f.list.rows.dropFirst().allSatisfy { $0.lead == .ring && !$0.openable }, "第一件正在做、后面的排着；还没出卡片的不能点")
    agent4.upsertTool(id: "w1", title: "搜索：上海 周三 天气", kind: .search, status: "completed", detail: nil)
    say4(block(WX("12–17", "小雨")))
}
then(0.4) {
    check(s4.rail.window.isVisible && nowRows(s4) == ["wx"], "天气卡出现在「现状」")
    check(marks("wx", s4) == [.fresh("新")] && st4("wx")?.arrivedLive == true && s4.rail.folder.readingID == nil, "跑着时到的：那一行标「新」，不自己点开结果卡（\(marks("wx", s4))）")
    check(chip4("看天气")?.state == .done && chip4("看天气")?.unseen == true, "计划：看天气 ✓ + 蓝点")
    check(openRow("wx", s4), "点开天气卡")
}
then(0.3) {
    check(st4("wx")?.seenVersion == 1 && marks("wx", s4).isEmpty && chip4("看天气")?.unseen == false, "点开 = 看过：「新」没了，计划小块的蓝点也没了")
    // 正读着的来了新版：不在眼前换，顶上「有更新 · 换上」
    say4(block(WX("11–15", "中雨 · 傍晚雷阵雨")))
}
then(0.4) {
    let st = st4("wx")
    check(st?.version == 1 && st?.pendingCard != nil && v4("wx")?.card?.big == "12–17", "正读着：先不换（还是旧的）")
    check(v4("wx")?.pendingBarText?.hasPrefix("有更新：") == true && hasButton("换上", in: s4.rail.window) && marks("wx", s4).contains(.fresh("有新版")), "顶上「有更新：… · 换上」，清单那一行标「有新版」（\(v4("wx")?.pendingBarText ?? "-")）")
    check(AICardLedger.describe(s4.current.cards["wx"]!, st!).hasSuffix("（新版还没换上：用户正在看旧的）"), "账本：新版挂着")
    check(press("换上", in: s4.rail.window), "点「换上」")
}
then(0.4) {
    let st = st4("wx")
    check(st?.version == 2 && st?.changes.count == 2 && st?.seenVersion == 2 && v4("wx")?.card?.big == "11–15" && s4.flashLog.contains("wx"), "换上了：版本 2，亮一下，记下改了啥，算看过")
    check(marks("wx", s4) == [.version(2)], "清单那一行：第 2 版（\(marks("wx", s4))）")
    check(press("刚更新 · 改了啥", in: s4.rail.window), "点标题旁的「刚更新 · 改了啥」")
}
then(0.3) {
    let t = folderText4()
    check(t.contains { $0.contains("12–17°C") && $0.contains("11–15°C") && $0.contains("中雨 · 傍晚雷阵雨") }, "展开：旧值划掉 → 新值")
    check(st4("wx")?.history.count == 1 && t.contains { $0.hasPrefix("第 2 / 2 版") }, "更新前那一版记下来了，右下角写着第几版")
    guard let wx = v4("wx") else { check(false, "找到天气卡"); return }
    check(pressIn("上一版", wx), "点 ‹ 看上一版")
}
then(0.3) {
    guard let wx = v4("wx") else { return }
    let t = allViews(wx).compactMap { $0.accessibilityValue() as? String }
    check(t.contains { $0.hasPrefix("在看第 1 / 2 版") } && hasButtonIn("回到最新", wx), "翻到第 1 版：顶上一条「在看第 1 / 2 版 · 回到最新」")
    check(wx.card?.big == "11–15" && st4("wx")?.version == 2 && st4("wx")?.changes.count == 2, "翻版本只是看：卡片和状态还是新版")
    check(pressIn("回到最新", wx), "点「回到最新」")
}
then(0.3) {
    guard let wx = v4("wx") else { return }
    check(!hasButtonIn("回到最新", wx) && allViews(wx).contains { ($0.accessibilityValue() as? String)?.hasPrefix("第 2 / 2 版") == true }, "回到最新：顶上那条没了，右下角回到第 2 版")
    // 正读着天气时来了一批决策卡：不抢，都排到清单最上面
    say4(block(FL("07:30 → 09:45")) + block(CAL("挪到周四 10:00")) + block(HT("¥680")) + block(NOTE("n1", "会议室", "3 楼 A 会议室")) + block(RES("p3", "备忘", "记得带充电器")))
}
then(0.4) {
    check(nowRows(s4) == ["fl", "cal", "ht", "n1", "wx", "p3"], "等你拍板的按到的先后排在上面，结果卡在下面（\(nowRows(s4))）")
    check(s4.rail.folder.readingID == "wx" && st4("fl")?.seenVersion == 0, "正读着的不换走；新到的没点开不算看过")
    check(["fl", "cal", "ht", "n1"].allSatisfy { folderRow($0, s4)?.row.lead == .waiting && folderRow($0, s4)?.row.amber == true }, "等你拍板的那几行琥珀")
    check(chip4("订机票")?.state == .wait && chip4("订机票")?.unseen == true && chip4("订酒店")?.state == .wait, "计划：订机票 / 订酒店 琥珀点（等你拍板）+ 蓝点")
    snapshotPair(s4, "3a_folder_arrived")
    // 没看过的更新：悄悄换
    say4(block(HT("¥640")))
}
then(0.4) {
    check(st4("ht")?.version == 2 && st4("ht")?.changes.isEmpty == true && !s4.flashLog.contains("ht"), "没看过、没在读的更新：原地悄悄换掉，不亮、不标")
    // 点计划里的「订酒店」：点开那张，算看过
    check(press("订酒店", in: s4.window), "点过程块里的「订酒店」")
}
then(0.4) {
    check(s4.rail.folder.readingID == "ht" && v4("ht") != nil && st4("ht")?.seenVersion == 2 && chip4("订酒店")?.unseen == false, "从计划小块跳过去：阅读区换成酒店卡，算看过")
    // 看过、现在没在读的更新：直接换，那一行标「刚更新」；再点开亮一下、说改了啥
    s4.closeFolderReading()
    s4.openInFolder("p3")
    say4(block(WX("9–13", "阴")))
}
then(0.4) {
    let st = st4("wx")
    check(st?.version == 3 && st?.pendingCard == nil && st?.isUnseen == true && st?.changes.isEmpty == false, "看过、没在读的更新：直接换上，记下改了啥，算没看过新版")
    check(marks("wx", s4) == [.version(3), .fresh("刚更新")], "清单那一行：第 3 版 · 刚更新（\(marks("wx", s4))）")
    check(openRow("wx", s4), "再点开天气卡")
}
then(0.4) {
    check(st4("wx")?.seenVersion == 3 && hasButton("刚更新 · 改了啥", in: s4.rail.window) && marks("wx", s4) == [.version(3)], "点开 = 看过新版，标题旁有「刚更新 · 改了啥」")
    check(openRow("cal", s4), "点开日历卡")
    say4(block(CAL("挪到周四 14:00")))
}
then(0.4) {
    check(st4("cal")?.pendingCard != nil && st4("cal")?.version == 1, "日历卡正读着：新版挂着")
    // 这时直接按旧版本的按钮：先换上新版、摊开改了啥，不执行
    check(press("挪过去", in: s4.rail.window), "按旧版本的「挪过去」")
}
then(0.3) {
    let st = st4("cal")
    check(st?.version == 2 && st?.pendingCard == nil && st?.recheck == true && msgs4.isEmpty, "先换上新版（版本 2），没交给 Agent")
    check(folderText4().contains { $0.hasPrefix("这张刚更新了，看一下改了啥，再按一次") && $0.contains("挪到周四 14:00") }, "改了啥摊开，请你再按一次")
    check(press("挪过去", in: s4.rail.window), "再按一次「挪过去」")
}
then(0.3) {
    check(msgs4.count == 1 && msgs4[0].contains("周三的周会和行程撞了") && st4("cal")?.recheck == false, "第二次才交给 Agent")
    check(s4.rounds.count == 1, "正在跑的时候点的：不另开一轮")
    check(chip4("查日历")?.state == .running && marks("cal", s4).contains(.working("在办")) && place("cal", s4) == .waiting, "计划：查日历 在办（转圈）；清单那一行标「在办」")
    newSeg4()
    // 拍过板的卡又更新：不改历史，旧的已过时，追加一张更正卡
    say4(block(CAL("周会取消了，不用挪", title: "周会取消了")))
}
then(0.5) {
    let r = s4.current
    check(st4("cal")?.stale == true && r.cards["cal-fix"]?.replaces == "cal" && r.alias["cal"] == "cal-fix", "拍过板（在办）的卡更新 → 旧的「已过时」，追加更正卡 cal-fix")
    check(place("cal", s4) == .withdrawn && place("cal-fix", s4) == .waiting, "旧的进「已完成 · 撤回的」，更正卡在「现状」等你拍板")
    check(folderRow("cal", s4)?.gistText.contains("后来有更正") == true && folderRow("cal", s4)?.row.gone == true, "旧的那行：划掉，写着后来有更正（\(folderRow("cal", s4)?.gistText ?? "-")）")
    check(chip4("查日历")?.state == .wait && chip4("查日历")?.unseen == true, "计划小块跟着更正卡：等你拍板 + 蓝点")
    check(openRow("cal-fix", s4) && folderText4().contains("更正"), "点开更正卡：带「更正」标签")
}
then(0.3) {
    guard let b = buttonView("挪过去", in: s4.rail.window), let w = b.window else { check(false, "找到更正卡的按钮"); return }
    mouseClick(w, at: center(b))
}
then(0.3) {
    check(msgs4.count == 2 && msgs4[1].contains("周会取消了") && st4("cal-fix")?.seenVersion == 1, "鼠标点更正卡上的按钮：交给了 Agent")
    newSeg4()
    // 撤回：看过的、没看过的都留在「撤回的」，不凭空消失
    say4(block(#"{"op":"drop","id":"wx","why":"预报不准，等明早再看"}"#) + block(#"{"op":"drop","id":"n1","why":"改线上了"}"#))
}
then(0.4) {
    check(st4("wx")?.dropped == "预报不准，等明早再看" && place("wx", s4) == .withdrawn && folderRow("wx", s4)?.row.gist == "撤回了：预报不准，等明早再看", "看过的撤回 → 「已完成 · 撤回的」，写着原因（\(folderRow("wx", s4)?.row.gist ?? "-")）")
    check(st4("n1")?.dropped == "改线上了" && st4("n1")?.removed == false && place("n1", s4) == .withdrawn && folderRow("n1", s4) != nil, "没看过的撤回 → 也留在「撤回的」")
    check(openRow("wx", s4) && v4("wx")?.mode == .readOnly && folderText4().contains("已完成 · 撤回的 · 只能看"), "点开撤回的：只能看")
    // 正在看的撤回 → 顶上「这张撤回了 · 收起」
    check(openRow("p3", s4), "点开备忘")
    say4(block(#"{"op":"drop","id":"p3","why":"不用带了"}"#))
}
then(0.4) {
    check(st4("p3")?.pendingDrop == "不用带了" && st4("p3")?.dropped == nil && v4("p3")?.pendingBarText == "这张撤回了：不用带了", "正在看的撤回：顶上「这张撤回了 · 收起」（\(v4("p3")?.pendingBarText ?? "-")）")
    check(v4("p3").map { pressIn("收起", $0) } == true, "点「收起」")
}
then(0.4) {
    check(st4("p3")?.dropped == "不用带了" && place("p3", s4) == .withdrawn, "收起 → 「已完成 · 撤回的」")
    check(pressOn("fl", "订这班", s4), "点开航班，订了")
}
then(0.3) {
    check(msgs4.count == 3 && st4("fl")?.isActed == true, "航班交给 Agent 在办")
    newSeg4()
    say4(block(#"{"op":"drop","id":"fl","why":"航班取消了"}"#))
}
then(0.4) {
    check(st4("fl")?.stale == true && st4("fl")?.dropped == nil && st4("fl")?.staleNote == "航班取消了" && place("fl", s4) == .withdrawn, "拍过板的撤回 → 留着标「已过时」")
    check(folderRow("fl", s4)?.gistText.contains("航班取消了") == true, "那一行写撤回的原因（\(folderRow("fl", s4)?.gistText ?? "-")）")
    // 交回 Agent 的事没办成：计划小块变琥珀 !
    check(pressOn("ht", "订这家", s4), "订酒店")
}
then(0.2) {
    check(chip4("订酒店")?.state == .running, "计划：订酒店 在办")
    newSeg4()
    say4(block(#"{"op":"status","id":"ht","ok":false,"line":"满房了"}"#) + block(RES("p4", "签证", "港澳通行证在抽屉里")))
}
then(0.4) {
    check(chip4("订酒店")?.state == .failed && st4("ht")?.failed == "满房了", "回报没办成 → 计划小块琥珀 !（没办成）")
    check(place("ht", s4) == .waiting && folderRow("ht", s4)?.row.amber == true && folderRow("ht", s4)?.row.gist == "满房了", "那一行还在「现状」：琥珀，写着满房了")
    snapshotPair(s4, "3a_folder_states")
    agent4.setRunning(false)
    let f = s4.capsule.field
    f.stringValue = "那就换一家"
    f.sendAction(f.action, to: f.target)
}
then(0.3) {
    let h = hidden4.last ?? ""
    log("  账本：\(h)")
    check(h.contains("wx「上海天气」：撤回了；") && h.contains("n1「会议室」：撤回了") && h.contains("p3「备忘」：撤回了；"), "账本：撤回的都写着")
    check(h.contains("n1「会议室」：撤回了（用户没看过）"), "账本：没看过就撤回的，告诉 Agent「用户没看过」")
    check(h.contains("cal「周三的周会和行程撞了」：已过时") && h.contains("cal-fix「周会取消了」：点了「挪过去」") && h.contains("fl「去程航班」：已过时"), "账本：已过时、更正卡")
    check(h.contains("ht「酒店 · 周三住一晚」：点了「订这家」，没成功（满房了）") && h.contains("p4「签证」：没看过"), "账本：没办成、没看过")
    check(press("关闭", in: s4.window), "关闭")
}

// ================= 一摞（3b）：叠起来、点了就翻、5 秒内能撤销、并成一批、回报 ✓、自动重试 3 次 =================

check(AgentShellTiming() == AgentShellTiming(undo: 5, undoMax: 15, flip: 0.3, retries: [2, 5, 10], hoverHold: 2),
      "默认时间：5 秒撤销、连着拍最多 15 秒、0.3 秒翻页、2 / 5 / 10 秒自动重试、指针 2 秒内动过才算在操作")

var agent6: AgentCard!
var s6: AgentCardShell { agent6.impl }
var msgs6: [String] = []
/// 被问「做了吗」时 Agent 怎么回（按先后用掉）："fail:原因" 回报没成功；"silent" 不回报就结束这一轮；"ok:id:那句" 回报办好了
var answers6: [String] = []
func v6(_ id: String) -> AICardView? { s6.rail.view(for: id) }
func st6(_ id: String) -> AICardState? { s6.current.states[id] }
func rows6() -> [AgentProcessedModel.Row] { s6.rail.processed.superview != nil ? (s6.rail.processed.model?.rows ?? []) : [] }
func row6(_ id: String) -> AgentProcessedModel.Row? { rows6().first { $0.id == id } }
func status(_ id: String, ok: Bool, _ line: String) -> String { block(#"{"op":"status","id":"\#(id)","ok":\#(ok),"line":"\#(line)"}"#) }
var due6: CFTimeInterval = 0
var first6: CFTimeInterval = 0
let LEO6 = #"{"id":"leo","type":"choice","title":"和 Leo 约评审","icon":"com.apple.iCal","note":"你们俩都空","options":[{"title":"周二 12/1 10:00–11:00","sub":"两个人上午都空","recommended":true,"actions":[{"title":"发邀请给 Leo","do":"agent","style":"primary","busy":"发送中…","done":"邀请已发出"}]},{"title":"周三 12/2 14:00–15:00","sub":"Leo 15:30 还有会","actions":[{"title":"发周三的邀请","do":"agent","style":"primary"}]}]}"#
let HANNE6 = #"{"id":"hanne","type":"draft","title":"回复 Hanne","icon":"com.apple.mail","note":"周五下午茶","tones":[{"name":"简短","text":"好呀，周五见！"}],"actions":[{"title":"发送给 Hanne","do":"agent","style":"primary","busy":"发送中…","done":"已发送"}]}"#
let MIA6 = #"{"id":"mia","type":"confirm","title":"合同终稿转给法务","note":"Mail · 转发","kv":{"收件人":"法务","附件":"合同终稿.pdf"},"actions":[{"title":"转发","do":"agent","style":"primary","busy":"转发中…","done":"已转发"},{"title":"先不转","do":"local","style":"tertiary","done":"先不转"}]}"#
let ARCH6 = #"{"id":"arch","type":"object","title":"已经办好","rows":[{"title":"8 封通知归档了","sub":"分享会也加进了日历"}]}"#

then(0.4) {
    inOldRail = true
    agent6 = oldRail { panel.openAgentCard(question: "帮我把今天的收件箱处理一下", near: CGPoint(x: vis.midX - 200, y: vis.minY + 110), agentName: "Codex", appBundleID: "com.apple.mail") }
    // 时间调短：撤销期 1.2 秒、连着拍最多 1.6 秒、自动重试 0.3 / 0.5 / 0.7 秒（照 5 / 15 秒、2 / 5 / 10 秒的路子走）
    s6.timing = AgentShellTiming(undo: 1.2, undoMax: 1.6, flip: 0.3, retries: [0.3, 0.5, 0.7], hoverHold: 2)
    agent6.onCardAction = { m in
        msgs6.append(m)
        if !agent6.isRunning { agent6.setRunning(true) }
        guard m.contains("做了吗"), !answers6.isEmpty else { return }
        let a = answers6.removeFirst()
        later(0.05) {
            if a.hasPrefix("fail:") { agent6.setMessage(status("hanne", ok: false, String(a.dropFirst(5)))) }
            agent6.setRunning(false)
        }
    }
    agent6.setRunning(true)
    agent6.setMessage("今天 13 封：8 封通知归档了，剩下 3 件要你拍板。" + block(LEO6) + block(HANNE6) + block(MIA6) + block(ARCH6))
}
then(0.4) {
    check(s6.rail.deckPile.superview == nil && v6("leo")?.superview != nil && v6("mia")?.superview != nil, "还在跑（边做边报）：要你拍板的照常一张张出来，不叠")
    agent6.setRunning(false)
}
then(0.45) {
    let r = s6.rail
    check(s6.current.deckOn && s6.current.deckQueue == ["mia", "leo", "hanne"], "这一轮结束、3 张要你拍板 → 叠成一摞：确认类在前，再按到的先后（\(s6.current.deckQueue)）")
    check(r.deckPile.superview != nil && r.deckPile.card === v6("mia") && r.deckTopID == "mia", "最上面那张整张（转给法务）")
    check(v6("leo")?.superview == nil && v6("hanne")?.superview == nil && !s6.isOnScreen("leo"), "后面两张压在下面，看不见")
    check(r.deckPile.count == 3 && r.deckPile.drawnRect.maxY > r.deckPile.card!.frame.maxY + 6, "后面露出两张的边角（和结果卡那摞一个样子）")
    check(visibleTexts(in: r.window).contains("要你拍板 1 / 3") && r.deckHeader.dotLooks == ["on", "off", "off"], "标题上面一行「要你拍板 1 / 3」+ 3 个小圆点（\(r.deckHeader.dotLooks)）")
    check(hasButton("稍后", in: r.window) && hasButton("要你拍板第 1 件，共 3 件；摊开看全部", in: r.window), "有「稍后」；「要你拍板 1 / 3 ⌄」能点")
    check(v6("mia")?.amber == true && v6("mia")?.collapsible == false, "确认卡在最上面：琥珀描边，不能单独收起")
    check(visibleTexts(in: r.window).contains("卡片 4") && visibleTexts(in: r.window).contains("3 件等你"), "栏头：卡片 4 · 3 件等你")
    check(r.orderedIDs == ["mia", "leo", "hanne", "arch"], "模型顺序：一摞（最上面的在前）再结果卡（\(r.orderedIDs)）")
    snapshotPair(s6, "3b_deck")
    check(press("稍后", in: r.window), "点「稍后」")
}
then(0.45) {
    check(s6.current.deckQueue == ["leo", "hanne", "mia"] && s6.rail.deckPile.card === v6("leo"), "「稍后」：转给法务放到最后，下一张（约评审）升上来（\(s6.current.deckQueue)）")
    check(st6("mia")?.deferred == true && visibleTexts(in: s6.rail.window).contains("要你拍板 1 / 3") && msgs6.isEmpty, "还是 1 / 3（稍后不算处理，什么都没发）")
    check(press("要你拍板第 1 件，共 3 件；摊开看全部", in: s6.rail.window), "点「要你拍板 1 / 3 ⌄」")
}
then(0.45) {
    let r = s6.rail
    check(s6.current.deckSpread && r.deckPile.superview == nil && ["leo", "hanne", "mia"].allSatisfy { id in r.outerBlocks.contains { $0 === v6(id) } }, "摊开：3 张都整张排出来")
    check(r.deckSpreadBlock.shownText == "还有 3 件要你拍板 · 挑一张先处理" && hasButton("叠回一摞", in: r.window), "上面一行「还有 3 件要你拍板 · 收起」")
    snapshotPair(s6, "3b_deck_spread")
    check(press("叠回一摞", in: r.window), "点「收起」叠回去")
}
then(0.45) {
    check(!s6.current.deckSpread && s6.rail.deckPile.card === v6("leo"), "叠回一摞，最上面还是约评审")
    check(press("发邀请给 Leo", in: s6.rail.window), "最上面那张点「发邀请给 Leo」")
    check(msgs6.isEmpty && st6("leo")?.deckPending == "o0:0" && rows6().isEmpty, "先不交出去：待发（还在最上面，「处理过」里还没有）")
}
then(0.15) {
    check(s6.rail.deckPile.card === v6("leo"), "0.3 秒内还在最上面")
}
then(0.3) {
    let r = s6.rail
    check(r.deckPile.card === v6("hanne") && s6.current.deckQueue == ["hanne", "mia"], "约 0.3 秒后翻到下一张（回复 Hanne 升上来）")
    check(row6("leo")?.phase == .pending && row6("leo")?.title == "和 Leo 约评审" && row6("leo")?.line == "发邀请给 Leo · 待发",
          "拍了的那张变成「处理过」里一行：和 Leo 约评审 · 发邀请给 Leo · 待发")
    let frac = r.processed.rowViews.first?.countdownFraction ?? -1
    check(frac > 0.2 && frac < 0.95, "前面一个倒计时圈在走（还剩 \(String(format: "%.2f", frac))）")
    check(r.processed.headText.hasPrefix("1 秒后把这 1 件一起交出去") && r.processed.headText.hasSuffix("还剩 2 件"), "上面一行：1 秒后把这 1 件一起交出去 · 还剩 2 件（\(r.processed.headText)）")
    check(hasButton("撤销：和 Leo 约评审", in: r.window), "后面「撤销」")
    check(visibleTexts(in: r.window).contains("要你拍板 2 / 3") && r.deckHeader.dotLooks == ["ok", "on", "off"], "要你拍板 2 / 3，第一个小圆点变绿（\(r.deckHeader.dotLooks)）")
    check(s6.process.currentTitle == "1 件拍好了，马上一起交出去", "过程块：1 件拍好了，马上一起交出去（\(s6.process.currentTitle)）")
    snapshotPair(s6, "3b_deck_pending")
    check(press("撤销：和 Leo 约评审", in: r.window), "点「撤销」")
}
then(0.4) {
    check(s6.rail.deckPile.card === v6("leo") && s6.current.deckQueue.first == "leo" && rows6().isEmpty && st6("leo")?.deckPending == nil, "撤销：约评审回到最上面，「处理过」里没了")
    check(s6.batchTimes == nil && visibleTexts(in: s6.rail.window).contains("要你拍板 1 / 3"), "这一批没了，又是 1 / 3")
}
then(1.3) {
    check(msgs6.isEmpty, "过了撤销期也什么都没发出去")
    // 连着拍两张：并成一批，计时重来（从第一件算最多等 1.6 秒）
    check(press("发邀请给 Leo", in: s6.rail.window), "再点「发邀请给 Leo」")
    first6 = s6.batchTimes?.first ?? 0
    due6 = s6.batchTimes?.due ?? 0
}
then(0.6) {
    check(s6.rail.deckPile.card === v6("hanne"), "翻到回复 Hanne")
    check(press("发送给 Hanne", in: s6.rail.window), "接着点「发送给 Hanne」（还在撤销期里）")
    let b = s6.batchTimes
    check(b?.count == 2 && (b?.due ?? 0) > due6 + 0.3 && abs((b?.due ?? 0) - (first6 + 1.6)) < 0.05,
          "并进同一批：计时重来，但从第一件算最多等 1.6 秒（产品里是 15 秒）")
}
then(0.45) {
    check(row6("hanne")?.phase == .pending && rows6().map(\.id) == ["leo", "hanne"], "两件都待发")
    check(s6.process.currentTitle == "2 件拍好了，马上一起交出去", "过程块：2 件拍好了，马上一起交出去（\(s6.process.currentTitle)）")
    check(s6.rail.processed.headText.contains("把这 2 件一起交出去"), "上面一行：…把这 2 件一起交出去（\(s6.rail.processed.headText)）")
    check(s6.rail.deckPile.superview == nil && s6.rail.outerBlocks.contains { $0 === v6("mia") } && v6("mia")?.headerAccessory == nil,
          "只剩一张要你拍板：照常展开（没有「要你拍板 i / n」那行）")
    snapshotPair(s6, "3b_deck_batch")
}
then(1.0) {
    check(msgs6.count == 1, "到点：只发了一条（\(msgs6.count)）")
    let m = msgs6.first ?? ""
    check(m.hasPrefix("【卡片操作】用户一起拍板了 2 件：") && m.contains("「和 Leo 约评审」（id: leo）选了「周二 12/1 10:00–11:00」")
          && m.contains("「回复 Hanne」（id: hanne）点了「发送给 Hanne」"), "两件合成一条隐藏消息（\(m.prefix(70))…）")
    check(row6("leo")?.phase == .sending && row6("hanne")?.phase == .sending && row6("leo")?.line == "发送中…", "那两行转圈，等回报")
    check(s6.rounds.count == 2 && s6.process.currentTitle == "正在思考…", "没在跑时交出去：马上另开一轮，过程块照在跑的写（\(s6.process.currentTitle)）")
    check(s6.rail.processed.headText.hasPrefix("处理过 2 件 · 后台在做 2 件") && s6.rail.processed.headText.hasSuffix("还剩 1 件"), "上面一行：处理过 2 件 · 后台在做 2 件 … 还剩 1 件（\(s6.rail.processed.headText)）")
    check(s6.isActive, "后台还在做：点别处不收起")
    // Agent 回报：Leo 办好了，Hanne 网络超时（之后自动重试：再超时一次、两次都没回报）
    answers6 = ["fail:网络超时", "silent", "silent"]
    agent6.setMessage("邀请发出去了，Hanne 那封没发成。" + status("leo", ok: true, "约了 周二 10:00") + status("hanne", ok: false, "网络超时"))
}
then(0.1) {
    check(row6("leo")?.phase == .done && row6("leo")?.line == "约了 周二 10:00" && st6("leo")?.done.contains("o0:0") == true, "回报办好了：那一行 ✓、写上回报的那句")
    check(row6("hanne")?.phase == .retrying && row6("hanne")?.line == "网络超时 · 0.3 秒后自动重试", "没成功：先不找你，转圈 +「0.3 秒后自动重试」（\(row6("hanne")?.line ?? "-")）")
    snapshotPair(s6, "3b_deck_retry")
    agent6.setRunning(false)
}
then(0.1) {
    check(s6.process.currentTitle == "后台在做 1 件", "过程块：后台在做 1 件（等着重试的也算）（\(s6.process.currentTitle)）")
}
then(0.4) {
    check(msgs6.count == 2 && msgs6[1].hasPrefix("【卡片操作】「回复 Hanne」（id: hanne，点的是「发送给 Hanne」）做了吗？没做就做；做了就只回报 status。"),
          "第 1 次自动重试：问「做了吗？没做就做；做了就只回报 status」（\(msgs6.last?.prefix(40) ?? "")）")
    check(row6("hanne")?.phase == .retrying && row6("hanne")?.line == "网络超时 · 0.5 秒后自动重试", "又超时：0.5 秒后再试（\(row6("hanne")?.line ?? "-")）")
}
then(0.6) {
    check(msgs6.count == 3 && row6("hanne")?.line == "没回报 · 0.7 秒后自动重试", "第 2 次：这一轮结束了也没回报 → 0.7 秒后再试（\(row6("hanne")?.line ?? "-")）")
}
then(1.0) {
    let r = s6.rail
    check(msgs6.count == 4 && row6("hanne")?.phase == .failed && row6("hanne")?.line == "没回报 · 自动重试了 3 次",
          "第 3 次也没回报：那一行琥珀「没回报 · 自动重试了 3 次」（\(msgs6.count)，\(row6("hanne")?.line ?? "-")）")
    check(r.processed.rowViews.first { $0.row.id == "hanne" }?.pillLabels == ["重试：回复 Hanne", "改一下：回复 Hanne"], "后面「重试」「改一下」")
    check(s6.process.currentTitle == "有 1 件没成功", "过程块：有 1 件没成功（\(s6.process.currentTitle)）")
    check(s6.process.currentSub == "自动重试了 3 次，看下面那行", "灰字：自动重试了 3 次，看下面那行（\(s6.process.currentSub)）")
    check(st6("hanne")?.failed == "没回报" && st6("hanne")?.busy.isEmpty == true && !s6.isActive, "不再转圈；没有在等的了（点别处能收起）")
    snapshotPair(s6, "3b_deck_failed")
    check(press("改一下：回复 Hanne", in: r.window), "点「改一下」")
}
then(0.3) {
    check(s6.noteEditing == "hanne" && s6.rail.noteView(for: "hanne")?.orphan == true,
          "「改一下」：开标注输入框；卡在「处理过」里、不在栏里 → 单独排着、写着卡片标题")
    s6.handleEscape()       // 不写了（后面测晚到的回报）
    check(s6.noteEditing == nil && s6.notes.isEmpty, "Esc：没写字的标注拿掉")
    // 晚到的回报照样认
    agent6.setMessage(status("hanne", ok: true, "已发给 Hanne"))
}
then(0.3) {
    check(row6("hanne")?.phase == .done && row6("hanne")?.line == "已发给 Hanne" && st6("hanne")?.failed == nil, "晚到的回报：那一行变 ✓（\(row6("hanne")?.line ?? "-")）")
    check(s6.process.currentTitle != "有 1 件没成功", "过程块不再写没成功（\(s6.process.currentTitle)）")
    // 剩下那张照常展开，点了照样先待发（和同一批一起交出去）
    check(press("转发", in: s6.rail.window), "最后一张点「转发」")
}
then(0.45) {
    check(row6("mia")?.phase == .pending && row6("mia")?.line == "转发 · 待发" && msgs6.count == 4, "最后一张也先待发，能撤销")
    check(s6.rail.processed.headText.hasPrefix("1 秒后把这 1 件一起交出去"), "上面一行在倒数（\(s6.rail.processed.headText)）")
}
then(1.2) {
    check(msgs6.count == 5 && msgs6[4].hasPrefix("【卡片操作】用户在卡片「合同终稿转给法务」（id: mia）上点了「转发」") && msgs6[4].contains("status 报告 mia"),
          "只有一件：照单张的格式交出去（\(msgs6.last?.prefix(40) ?? "")）")
    agent6.setMessage(status("mia", ok: true, "已转给法务"))
    agent6.setRunning(false)
}
then(0.4) {
    // 每交出去一批另开一轮：前两件跟着它们那一轮走了，这一轮只剩最后交的这件
    check(rows6().map(\.id) == ["mia"] && rows6().allSatisfy { $0.phase == .done } && s6.rail.processed.headText == "处理过 1 件 | 都处理完了", "最后一批 ✓：处理过 1 件 · 都处理完了（\(s6.rail.processed.headText)）")
    check([("leo", "o0:0"), ("hanne", "a0"), ("mia", "a0")].allSatisfy { id, key in s6.rounds.contains { $0.states[id]?.done.contains(key) == true } }, "三件都办好了")
    check(s6.rail.usedOrder.isEmpty, "一摞里处理的不进「用过的」（在「处理过」里）")
    check(press("合同终稿转给法务", in: s6.rail.window), "点 ✓ 那一行")
}
then(0.35) {
    check(s6.rail.rowCardView?.mode == .readOnly && s6.rail.rowCardView?.card?.id == "mia", "下面打开原卡（只读）")
    snapshotPair(s6, "3b_deck_done")
    let h = agent6.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("leo「和 Leo 约评审」：选了「周二 12/1 10:00–11:00」") && h.contains("hanne「回复 Hanne」：点了「发送给 Hanne」"), "账本：一摞里拍的几件（\(h.prefix(90))…）")
    check(press("关闭", in: s6.window), "关闭")
    inOldRail = false
}
// ---- 同样几件放进卡片夹：不叠一摞、没有撤销期，拍一件马上交一件，拍完自己换到下一张等你的 ----
then(0.4) {
    msgs6 = []
    agent6 = panel.openAgentCard(question: "帮我把今天的收件箱处理一下", near: CGPoint(x: vis.midX - 200, y: vis.minY + 110), agentName: "Codex", appBundleID: "com.apple.mail")
    agent6.onCardAction = { m in msgs6.append(m); if !agent6.isRunning { agent6.setRunning(true) } }
    agent6.setRunning(true)
    agent6.setMessage("今天 13 封：8 封通知归档了，剩下 3 件要你拍板。" + block(LEO6) + block(HANNE6) + block(MIA6) + block(ARCH6))
    agent6.setRunning(false)
}
then(0.45) {
    check(!s6.current.deckOn && s6.rail.deckPile.superview == nil, "3 张要你拍板：不叠成一摞")
    check(nowRows(s6) == ["leo", "hanne", "mia", "arch"] && s6.rail.folder.readingID == "leo", "清单里一件一行，按到的先后；第一张自己点开（\(nowRows(s6))）")
    check(folderRow("mia", s6)?.row.lead == .waiting && s6.undecidedCount == 3, "三件都等你拍板")
    snapshotPair(s6, "3b_folder")
    check(press("发邀请给 Leo", in: s6.rail.window), "点「发邀请给 Leo」")
}
then(0.2) {
    check(msgs6.count == 1 && msgs6[0].contains("「和 Leo 约评审」（id: leo）") && s6.batchTimes == nil && st6("leo")?.deckPending == nil, "马上交出去，没有撤销期、不攒成一批（\(msgs6.count)）")
    check(s6.rounds.count == 2 && s6.isActive && marks("leo", s6).contains(.working("在办")) && s6.undecidedCount == 2, "另开一轮去办；那一行标「在办」，还剩 2 件等你")
    agent6.setMessage("邀请发出去了。" + status("leo", ok: true, "约了 周二 10:00"))
}
then(0.7) {
    check(place("leo", s6) == .decided && folderRow("leo", s6)?.gistText.contains("约了 周二 10:00") == true, "办好了：挪到「已完成 · 你拍板的」，写着回报那句")
    check(s6.rail.folder.readingID == "hanne", "阅读区自己换到下一张等你的（\(s6.rail.folder.readingID ?? "-")）")
    check(pressOn("hanne", "发送给 Hanne", s6), "点「发送给 Hanne」")
}
then(0.2) {
    check(msgs6.count == 2 && s6.rounds.count == 2, "正在跑：照样马上交出去，不另开一轮")
    agent6.setMessage("都发了。" + status("hanne", ok: true, "已发给 Hanne"))
    agent6.setRunning(false)
}
then(0.7) {
    check(place("hanne", s6) == .decided && s6.rail.folder.readingID == "mia", "又换到最后一张（\(s6.rail.folder.readingID ?? "-")）")
    check(press("先不转", in: s6.rail.window), "点「先不转」（本地的）")
}
then(0.7) {
    check(msgs6.count == 2 && place("mia", s6) == .decided && s6.undecidedCount == 0, "本地的不交给 Agent，也算拍过板")
    check(s6.rail.folder.readingID == nil && nowRows(s6) == ["arch"], "没有等你的了：阅读区收起，「现状」只剩结果卡（\(nowRows(s6))）")
    let h = agent6.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("leo「和 Leo 约评审」：选了「周二 12/1 10:00–11:00」") && h.contains("hanne「回复 Hanne」：点了「发送给 Hanne」"), "账本：拍过的几件（\(h.prefix(90))…）")
    check(press("关闭", in: s6.window), "关闭")
}

// ---- 单张卡交回 Agent：没回报 / 没成功自动重试 3 次、琥珀「重试」「改一下」、晚到的回报；过程块标题；指针停在卡上的规矩 ----
var agent7: AgentCard!
var s7: AgentCardShell { agent7.impl }
var msgs7: [String] = []
var answers7: [String] = []
var buf7 = ""
func say7(_ more: String) { buf7 += more; agent7.setMessage(buf7) }
func v7(_ id: String) -> AICardView? { s7.rail.view(for: id) }
func st7(_ id: String) -> AICardState? { s7.current.states[id] }
func hover7(_ id: String, _ inside: Bool) {
    guard let v = v7(id), let w = v.window,
          let e = NSEvent.enterExitEvent(with: inside ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
    if inside { v.mouseEntered(with: e) } else { v.mouseExited(with: e) }
}
func move7(_ id: String) {
    guard let v = v7(id), let w = v.window,
          let e = NSEvent.mouseEvent(with: .mouseMoved, location: center(v), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
    v.mouseMoved(with: e)
}
let PLAN7 = #"{"op":"plan","tasks":[{"id":"ht","title":"订酒店"},{"id":"taxi","title":"约车"}]}"#
let HT7 = #"{"id":"ht","type":"choice","title":"酒店 · 周三住一晚","options":[{"title":"陆家嘴万怡 · ¥680","sub":"走路 5 分钟到客户","recommended":true,"actions":[{"title":"订这家","do":"agent","style":"primary","busy":"预订中…","done":"已预订"}]}]}"#
let TAXI7 = #"{"id":"taxi","type":"object","title":"约车","need":true,"rows":[{"title":"周三 7:30 · 家 → 宝安机场","sub":"专车"}],"actions":[{"title":"约好车","do":"agent","style":"primary","busy":"约车中…","done":"约好了"}]}"#
func WX7(_ t: String) -> String { #"{"id":"wx","type":"metric","title":"上海天气","big":"\#(t)","unit":"°C","sub":"周三"}"# }
let MIA7 = #"{"id":"mia7","type":"object","title":"回复 Mia","rows":[{"title":"Re: City Cycling Guide","sub":"英文版写好了"}],"actions":[{"title":"发给 Mia","do":"agent","style":"primary","busy":"发送中…","done":"已发送"}]}"#

func open7() {
    msgs7 = []
    answers7 = []
    buf7 = ""
    agent7 = panel.openAgentCard(question: "帮我订下周三的酒店和车", near: CGPoint(x: vis.midX - 200, y: vis.minY + 110), agentName: "Codex", appBundleID: "com.apple.mail")
    s7.timing = AgentShellTiming(undo: 1.2, undoMax: 2.0, flip: 0.3, retries: [0.3, 0.5, 0.7], hoverHold: 0.6)
    agent7.onCardAction = { m in
        msgs7.append(m)
        buf7 = ""           // 交回 Agent 是新的一段：回答从头累计
        if !agent7.isRunning { agent7.setRunning(true) }
        guard m.contains("做了吗"), !answers7.isEmpty else { return }
        let a = answers7.removeFirst()
        later(0.05) {
            if a.hasPrefix("fail:") { say7(block(#"{"op":"status","id":"ht","ok":false,"line":"\#(a.dropFirst(5))"}"#)) }
            else if a.hasPrefix("ok:") {
                let p = a.split(separator: ":", maxSplits: 2).map(String.init)
                say7(block(#"{"op":"status","id":"\#(p[1])","ok":true,"line":"\#(p[2])"}"#))
                agent7.setRunning(false)
            } else { agent7.setRunning(false) }
        }
    }
    agent7.onFollowUp = { text in agent7.appendUser(text); agent7.setRunning(true) }
    agent7.setRunning(true)
    say7(block(PLAN7) + block(HT7) + block(TAXI7) + block(WX7("12–17")))
}
// 指针停在卡上的规矩只剩旧排法用得上：卡片夹里正读的那张恒算在操作、没读的看不见
then(0.4) {
    inOldRail = true
    oldRail { open7() }
}
then(0.4) {
    // 指针停在卡上：最近 0.6 秒（产品里 2 秒）在它上面动过才算在操作
    check(v7("wx") != nil && v7("ht")?.superview != nil && v7("taxi")?.superview != nil && s7.rail.deckPile.superview == nil, "三张卡出来了（在跑，不叠）")
    hover7("wx", true)
    say7(block(WX7("11–15")))
}
then(0.2) {
    check(st7("wx")?.pendingCard != nil && st7("wx")?.version == 1 && s7.hoverHolds("wx"), "指针刚进来：算在操作，新版先挂着")
}
then(0.7) {
    check(!s7.hoverHolds("wx") && st7("wx")?.pendingCard == nil && st7("wx")?.version == 2, "指针停着不动超过 0.6 秒：不算在操作了，新版换上")
    hover7("wx", false)
    hover7("wx", true)
}
then(0.4) {
    move7("wx")          // 指针在卡上挪了一下
}
then(0.4) {
    check(s7.hoverHolds("wx"), "一直在挪：还算在操作")
    say7(block(WX7("10–14")))
}
then(0.15) {
    check(st7("wx")?.pendingCard != nil && st7("wx")?.version == 2, "在操作时更新：先挂着")
}
then(0.6) {
    check(st7("wx")?.pendingCard == nil && st7("wx")?.version == 3, "停下来 0.6 秒后：换上")
    hover7("wx", false)
    CursorHider.isHidden = true          // 随航点完：指针是被触摸藏起来的
    hover7("wx", true)
    say7(block(WX7("9–13")))
}
then(0.15) {
    check(!s7.hoverHolds("wx") && st7("wx")?.pendingCard == nil && st7("wx")?.version == 4, "指针被触摸藏起来时停在卡上：不算在操作，直接换")
    CursorHider.isHidden = false
    hover7("wx", false)
    agent7.close()
    inOldRail = false
}
then(0.4) { open7() }
then(0.4) {
    check(nowRows(s7) == ["ht", "taxi", "wx"] && s7.rail.folder.readingID == "ht" && s7.rail.deckPile.superview == nil, "三张卡在清单里，等你拍板的在前、第一张自己点开（\(nowRows(s7))，在读 \(s7.rail.folder.readingID ?? "-")）")
    // 先点约车，再点订酒店：过程块写最近按的那件
    check(pressOn("taxi", "约好车", s7), "点「约好车」")
}
then(0.1) {
    check(pressOn("ht", "订这家", s7), "再点「订这家」")
}
then(0.1) {
    check(msgs7.count == 2 && s7.process.currentTitle == "预订中…", "两件都交回 Agent；过程块写最近按的「预订中…」（\(s7.process.currentTitle)）")
    answers7 = ["fail:满房了", "fail:满房了", "fail:满房了"]
    say7(block(#"{"op":"status","id":"ht","ok":false,"line":"满房了"}"#))
}
then(0.15) {
    let st = st7("ht")
    check(st?.busy.contains("o0:0") == true && st?.failed == nil && st?.retryNote == "满房了 · 0.3 秒后自动重试", "没成功：按钮照样转圈，下面一行「满房了 · 0.3 秒后自动重试」（\(st?.retryNote ?? "-")）")
    check(st?.usedAt == nil && place("ht", s7) == .waiting && s7.rail.folder.readingID == "ht" && v7("ht")?.retryNoteText == "满房了 · 0.3 秒后自动重试", "卡片还在「现状」里读着，按钮在原处转圈")
    check(marks("ht", s7).contains(.working("在办")), "清单那一行标「在办」（\(marks("ht", s7))）")
    check(s7.process.currentTitle == "预订中…" && s7.process.currentSub == "满房了 · 0.3 秒后自动重试", "过程块：预订中… · 0.3 秒后自动重试（\(s7.process.currentSub)）")
    snapshotPair(s7, "3b_single_retry")
}
then(1.9) {
    let st = st7("ht")
    check(msgs7.count == 5 && msgs7[2].contains("「酒店 · 周三住一晚」（id: ht，点的是「订这家」）做了吗？"), "自动重试了 3 次（\(msgs7.count - 2) 条「做了吗」）")
    check(st?.failed == "满房了" && st?.retried == 3 && st?.busy.contains("o0:0") == false, "3 次都不行：标琥珀")
    check(visibleTexts(in: s7.rail.window).contains("满房了 · 自动重试了 3 次") && hasButton("改一下", in: s7.rail.window), "失败那行「满房了 · 自动重试了 3 次」+「改一下」")
    check((buttonView("订这家", in: s7.rail.window)?.accessibilityValue() as? String) == "重试", "按钮变琥珀「重试」")
    check(s7.process.currentTitle == "约车中…", "过程块不再写没成功那件的「预订中…」，换成还在办的「约车中…」（\(s7.process.currentTitle)）")
    check(s7.process.chipLooks.first { $0.title == "订酒店" }?.state == .failed, "计划小块：订酒店 琥珀 !")
    check(folderRow("ht", s7)?.row.amber == true && folderRow("ht", s7)?.row.gist == "满房了", "清单那一行琥珀，写着没成功的原因（\(folderRow("ht", s7)?.row.gist ?? "-")）")
    snapshotPair(s7, "3b_single_failed")
    agent7.interject("顺便看下天气", steering: true)
}
then(0.15) {
    check(s7.process.currentTitle == "2 件里做完 1 件 · 1 件没成功" && !s7.process.currentTitle.contains("等你拍板"),
          "过程块：没成功的不算「等你拍板」（\(s7.process.currentTitle)）")
    buf7 = ""
    say7("好。" + block(#"{"op":"status","id":"taxi","ok":true,"line":"约好了 · 7:30 楼下"}"#))
}
then(0.15) {
    check(st7("taxi")?.done.contains("a0") == true && st7("taxi")?.statusLine == "约好了 · 7:30 楼下", "约车回报办好了")
    // 晚到的回报：标了琥珀以后才说订好了
    say7(block(#"{"op":"status","id":"ht","ok":true,"line":"已预订 · 陆家嘴万怡"}"#))
}
then(0.6) {
    check(st7("ht")?.failed == nil && st7("ht")?.done.contains("o0:0") == true && place("ht", s7) == .decided && st7("ht")?.usedLine == "已预订 · 陆家嘴万怡",
          "晚到的回报照样认：不再琥珀，挪到「已完成 · 你拍板的」（\(place("ht", s7).map { "\($0)" } ?? "-")）")
    agent7.setRunning(false)
}
then(0.3) {
    check(s7.process.currentTitle == "2 件都办好了", "过程块：2 件都办好了（\(s7.process.currentTitle)）")
    let f = s7.capsule.field
    f.stringValue = "再回一下 Mia"
    f.sendAction(f.action, to: f.target)
}
then(0.2) {
    buf7 = ""
    say7("写好了。" + block(MIA7))
    agent7.setRunning(false)
}
then(0.4) {
    check(s7.rail.deckPile.superview == nil && place("mia7", s7) == .waiting && s7.rail.folder.readingID == "mia7", "只有一张要你拍板：自己点开（在读 \(s7.rail.folder.readingID ?? "-")）")
    check(press("发给 Mia", in: s7.rail.window), "点「发给 Mia」")
}
then(0.15) {
    check(msgs7.count == 6 && msgs7[5].contains("status 报告 mia7"), "单张卡：马上交回 Agent")
    answers7 = ["silent", "silent", "silent"]
    agent7.setRunning(false)        // 这一轮结束了，没回报
}
then(0.15) {
    let st = st7("mia7")
    check(st?.retryNote == "没回报 · 0.3 秒后自动重试" && st?.busy.contains("a0") == true && st?.usedAt == nil, "这一轮结束了还没回报：0.3 秒后自动重试，按钮照样转圈（\(st?.retryNote ?? "-")）")
}
then(1.9) {
    let st = st7("mia7")
    check(msgs7.count == 9 && st?.failed == "没回报" && st?.retried == 3, "自动重试 3 次都没回报：标琥珀（\(msgs7.count)）")
    check(s7.process.currentTitle == "有 1 件没成功", "过程块：有 1 件没成功（\(s7.process.currentTitle)）")
    check(press("改一下", in: s7.rail.window), "点「改一下」")
}
then(0.2) {
    check(s7.noteEditing == "mia7" && s7.rail.noteView(for: "mia7")?.orphan == false, "「改一下」：在这张卡下面开标注输入框")
    s7.handleEscape()
    answers7 = ["ok:mia7:已发给 Mia"]
    check(press("发给 Mia", in: s7.rail.window), "点琥珀的「重试」")
    check(msgs7.count == 10 && msgs7[9].hasPrefix("【卡片操作】「回复 Mia」（id: mia7，点的是「发给 Mia」）做了吗？") && st7("mia7")?.busy.contains("a0") == true
          && st7("mia7")?.failed == nil, "「重试」：先问做了没有（不会做两遍），按钮转圈（\(msgs7.last?.prefix(40) ?? "")）")
}
then(0.7) {
    check(st7("mia7")?.done.contains("a0") == true && st7("mia7")?.failed == nil && place("mia7", s7) == .decided, "重试后办好了：挪到「已完成 · 你拍板的」")
    check(s7.handoffs.isEmpty, "没有在等的了")
    check(press("关闭", in: s7.window), "关闭")
}

// ---- 视图卡（3c）：积木进卡片栏；画布一到先自检（进度）→ 出图；没过 → 隐藏消息【画布自检】交回改 → 改好的换上；
//   两轮都不行 →「图没画成 · 再画一次」→ 再要一版；一次回复最多 1 张画布（多的只显示 alt）；桥 tapkite.act = 点那个按钮、没声明的拦下；
//   在操作画布时来了新版 → 先在离屏查、旧的照样显示 →「有更新 · 换上」；新版没过照样交回改；摞起 / 两列里的视图卡；看不见时停掉网页进程、
//   露出来再载（不再自检）；飞进「用过的」的截图里有画布；⤢ 放大、Esc / 再点 ⤢ / 点外面收起；关卡片停掉所有画布
// 画布自检要等沙盒跑完（时间不固定）：不排进上面的固定时间表，最后按条件一步步等（flow）
enum FlowStep { case pause(TimeInterval, () -> Void); case wait(String, TimeInterval, () -> Bool) }
var flow: [FlowStep] = []
func fthen(_ d: TimeInterval, _ b: @escaping () -> Void) { flow.append(.pause(d, b)) }
func fwait(_ what: String, _ timeout: TimeInterval = 12, _ cond: @escaping () -> Bool) { flow.append(.wait(what, timeout, cond)) }
func runFlow(_ i: Int, done: @escaping () -> Void) {
    guard i < flow.count else { done(); return }
    switch flow[i] {
    case .pause(let d, let b):
        later(d) { b(); runFlow(i + 1, done: done) }
    case .wait(let what, let timeout, let cond):
        let start = Date()
        func poll() {
            if cond() { log("… 等到了：\(what)（\(String(format: "%.1f", Date().timeIntervalSince(start))) 秒）"); runFlow(i + 1, done: done); return }
            if Date().timeIntervalSince(start) > timeout { check(false, "等到：\(what)（\(Int(timeout)) 秒内没等到）"); runFlow(i + 1, done: done); return }
            later(0.05, poll)
        }
        poll()
    }
}

var agent8: AgentCard!
var s8: AgentCardShell { agent8.impl }
var msgs8: [String] = []
var buf8 = ""
func say8(_ more: String) { buf8 += more; agent8.setMessage(buf8) }
func v8(_ id: String) -> AICardView? { s8.rail.view(for: id) }
func cv8(_ id: String) -> AICanvasView? { v8(id)?.canvasView }
func st8(_ id: String) -> AICardState? { s8.current.states[id] }
func json8(_ d: [String: Any]) -> String { String(data: try! JSONSerialization.data(withJSONObject: d, options: [.withoutEscapingSlashes, .sortedKeys]), encoding: .utf8)! }
func hover8(_ id: String, _ inside: Bool) {
    guard let v = v8(id), let w = v.window,
          let e = NSEvent.enterExitEvent(with: inside ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: w.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
    if inside { v.mouseEntered(with: e) } else { v.mouseExited(with: e) }
}
/// 画布里某个元素的中心（窗口坐标）；找不到 nil。拿到后真的鼠标点一下（走窗口的事件分发，和随航转来的一样）
func canvasPoint(_ c: AICanvasView?, _ selector: String, _ done: @escaping (NSPoint?) -> Void) {
    guard let wv = c?.liveWebView else { done(nil); return }
    wv.evaluateJavaScript("(function(){var e=document.querySelector(\"\(selector)\");if(!e)return null;var r=e.getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2]})()") { r, _ in
        guard let a = (r as? [NSNumber])?.map(\.doubleValue), a.count == 2 else { done(nil); return }
        done(wv.convert(NSPoint(x: a[0], y: a[1]), to: nil))
    }
}
func clickCanvas8(_ id: String, _ selector: String, _ what: String) {
    canvasPoint(cv8(id), selector) { p in
        guard let p, let w = cv8(id)?.window else { check(false, what + "（找不到 \(selector)）"); return }
        mouseClick(w, at: p)
        log("· " + what)
    }
}
/// 截图里画布那块是不是有东西（不是一片底色）：亮度的标准差
func imageSpread(_ img: NSImage, _ r: NSRect) -> Double {
    guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return 0 }
    let sx = CGFloat(rep.pixelsWide) / img.size.width, sy = CGFloat(rep.pixelsHigh) / img.size.height
    var vals: [Double] = []
    var y = r.minY + 4
    while y < r.maxY - 4 {
        var x = r.minX + 4
        while x < r.maxX - 4 {
            // 图是不翻转的：y 从下往上
            if let c = rep.colorAt(x: Int(x * sx), y: Int((img.size.height - y) * sy))?.usingColorSpace(.sRGB) {
                vals.append(Double(0.3 * c.redComponent + 0.59 * c.greenComponent + 0.11 * c.blueComponent))
            }
            x += 6
        }
        y += 6
    }
    guard !vals.isEmpty else { return 0 }
    let m = vals.reduce(0, +) / Double(vals.count)
    return (vals.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(vals.count)).squareRoot()
}
func writePNG(_ img: NSImage?, _ name: String) {
    guard let dir = snapshotDir, let img, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}

let ROUTE_SVG = """
<style>.use,.del{position:absolute;border-radius:999px;padding:5px 12px;font-size:11.5px;font-weight:600;cursor:pointer}.use{right:10px;bottom:10px;background:#fff;color:#111}.del{left:10px;top:10px;background:rgba(255,255,255,.12);color:var(--fg)}</style>\
<svg viewBox="0 0 348 200" width="100%" height="100%"><rect width="348" height="200" fill="#1b1d22"/>\
<path d="M24 150 C90 120 150 150 210 96 S290 50 318 60" fill="none" stroke="#3fb0ff" stroke-width="4" stroke-linecap="round"/>\
<circle cx="24" cy="150" r="6" fill="#7ee2a0"/><circle cx="318" cy="60" r="6" fill="#ffb547"/>\
<text x="34" y="176" fill="rgba(255,255,255,.93)" font-size="12">后海 D 口</text><text x="232" y="88" fill="rgba(255,255,255,.93)" font-size="12">深圳湾公园</text></svg>\
<div id="use" class="use" onclick="tapkite.act('save');this.textContent='已存 ✓'">用这条</div>\
<div id="del" class="del" data-a="delete" onclick="tapkite.act(this.dataset.a)">全删了</div>
"""
func flowSVG(_ tag: String) -> String {
    "<svg viewBox=\"0 0 348 180\" width=\"100%\" height=\"100%\"><rect width=\"348\" height=\"180\" fill=\"#1b1d22\"/>"
        + (0..<4).map { i in "<rect x=\"\(14 + i * 84)\" y=\"60\" width=\"68\" height=\"44\" rx=\"10\" fill=\"\(i == 2 ? "#ffb547" : "#3fb0ff")\" opacity=\".85\"/>"
            + "<text x=\"\(48 + i * 84)\" y=\"87\" text-anchor=\"middle\" fill=\"#111\" font-size=\"12\">\(["填单", "主管", "财务", "打款"][i])</text>" }.joined()
        + "<text x=\"14\" y=\"150\" fill=\"rgba(255,255,255,.62)\" font-size=\"11\">财务审核最慢 · \(tag)</text></svg>"
}
let BAD_SCRIPT = "<script>stations.forEach(function (s) { document.body.append(s); });</script>"
let BLANK_HTML = "<div style=\"width:100%;height:100%;background:#1b1d22\"></div>"
func canvas8(_ id: String, _ title: String, _ html: String, height: Int = 200, alt: String, primary: Bool = false) -> String {
    json8(["id": id, "type": "view", "kind": "canvas", "title": title, "height": height, "alt": alt, "html": html, "bridge": ["save": 0],
           "actions": [["title": "存到地图收藏", "do": "agent", "style": primary ? "primary" : "normal", "say": "把这条路线存到地图收藏", "busy": "收藏中…", "done": "已收藏"]]])
}
let Q4_8 = json8(["id": "q4", "type": "view", "title": "Q4 花钱节奏", "icon": "com.apple.iWork.Numbers", "note": "Numbers · Q4 预算", "alt": "已花 86 万，照这个速度 12/16 花完预算",
                  "blocks": [["stats": [["value": "86.0", "unit": "万", "label": "已花", "tone": "warn"], ["value": "124", "unit": "万", "label": "预算"]]],
                             ["line": ["series": [["name": "实际", "points": [["2026-10-01", 0], ["2026-10-20", 30], ["2026-11-10", 66], ["2026-11-23", 86]], "area": true]],
                                       "cap": 124, "now": "2026-11-23", "unit": "万"]]]])
let ROUTE8 = canvas8("route", "骑行路线", ROUTE_SVG, alt: "早高峰走滨海步道，14.2 km，约 52 分钟", primary: true)
var flowCheckRows = 0
let ROUTE2_8 = canvas8("route2", "备选路线", ROUTE_SVG, alt: "平时走沙河绿道，11 km，约 45 分钟")
/// 画布换走以前的那份（换走以后查它停没停）
var canvas8Was: AICanvasView?

fthen(0.4) {
    agent8 = panel.openAgentCard(question: "这季度花钱节奏和骑行路线画出来看看", near: CGPoint(x: vis.midX - 260, y: vis.minY + 110), agentName: "Codex", appBundleID: "com.apple.iWork.Numbers")
    s8.timing = AgentShellTiming(undo: 1.2, undoMax: 2.0, flip: 0.3, retries: [0.3, 0.5, 0.7], hoverHold: 30)
    agent8.onCardAction = { m in msgs8.append(m); buf8 = ""; if !agent8.isRunning { agent8.setRunning(true) } }
    agent8.onFollowUp = { text in agent8.appendUser(text); agent8.setRunning(true) }
    agent8.setRunning(true)
    say8("这季度已经花了 86 万，照这个速度 12/16 花完预算；骑行走滨海步道最顺。" + block(Q4_8) + block(ROUTE8) + block(ROUTE2_8))
}
fthen(0.35) {
    let r = s8.rail
    check(nowRows(s8) == ["route", "q4", "route2"] && r.folder.readingID == "route", "三张图流进清单；要你拍板的那张自己点开（\(nowRows(s8))）")
    let st = cv8("route")?.state
    check(st == .checking || st == .idle, "画布一到：先自检（\(String(describing: st))）")
    check(visibleTexts(in: r.window).contains("画好了，先自己看一眼"), "标题旁写「画好了，先自己看一眼」")
    check(!s8.conclusion.isHidden && s8.current.conclusion.hasPrefix("这季度已经花了 86 万"), "结论不等画布，先出来")
    check(v8("route")?.accessibilityLabel() == "骑行路线：早高峰走滨海步道，14.2 km，约 52 分钟", "朗读用 alt（\(v8("route")?.accessibilityLabel() ?? "")）")
    snapshotPair(s8, "3c_canvas_checking")
    agent8.setRunning(false)        // 这一轮先结束了，画布还在查
}
fwait("画布自检通过、淡入") { cv8("route")?.state == .shown }
fthen(1.0) {
    let c = cv8("route")
    check(c?.liveWebView != nil && c?.parked == false, "卡片里的网页开着")
    check(c?.progressLines.contains { $0.hasPrefix("都对了") } == true, "进度：写好了 → 在沙盒里跑一遍 → 看一眼截图 → 都对了（\(c?.progressLines.joined(separator: " → ") ?? "")）")
    check(st8("route").map { !$0.canvasPassed.isEmpty } == true && msgs8.isEmpty, "记成查过；没问题就什么都不发")
    check(!visibleTexts(in: s8.rail.window).contains("画好了，先自己看一眼"), "标题旁的进度字收起")
    snapshotPair(s8, "3c_canvas_shown")
    clickCanvas8("route", "#del", "画布里点「全删了」（tapkite.act('delete')，bridge 里没声明）")
}
fthen(0.5) {
    check(v8("route")?.canvasNoteText?.hasPrefix("已拦住：画布想做卡片里没声明的事") == true && msgs8.isEmpty, "没声明的：拦下，卡片上一行小字，什么都没发（\(v8("route")?.canvasNoteText ?? "-")）")
    check(st8("route")?.seenVersion == 1, "在画布里点了 = 看过")
    // 飞进「用过的」用的静态图：网页离屏画不出来，要把画布的截图贴在原处
    if let v = v8("route"), let c = v.canvasView, let img = v.snapshotImage() {
        let r = c.convert(NSRect(x: 0, y: 0, width: c.bounds.width, height: c.canvasHeight), to: v)
        let flipped = NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
        let spread = imageSpread(img, flipped)
        check(spread > 0.06 && c.still != nil, "飞走用的静态图里画布那块不是空的（亮度标准差 \(String(format: "%.3f", spread))）")
        writePNG(img, "3c_fly_snapshot")
    } else { check(false, "飞走用的静态图里画布那块不是空的") }
    clickCanvas8("route", "#use", "画布里点「用这条」（tapkite.act('save') → bridge 指第 0 个按钮）")
}
fthen(0.25) {
    let route = s8.current.cards["route"]!
    check(msgs8.count == 1 && msgs8[0] == AICardProtocol.actionMessage(card: route, key: "a0", action: route.actions[0]),
          "和点「存到地图收藏」一样：同一条隐藏消息（\(msgs8.first?.prefix(40) ?? "-")）")
    check(s8.handoffs["route"] != nil && st8("route")?.usedAt != nil, "照样等回报（自动重试的那套）、决策卡用完")
}
fthen(0.6) {
    check(place("route", s8) == .waiting && marks("route", s8).contains(.working("在办")) && cv8("route")?.liveWebView != nil, "还在办：留在「现状」读着，画布照常")
    canvas8Was = cv8("route")
    say8(block(#"{"op":"status","id":"route","ok":true,"line":"已存到地图收藏"}"#))
    agent8.setRunning(false)
}
fthen(0.6) {
    check(place("route", s8) == .decided && v8("route") == nil && canvas8Was != nil && canvas8Was?.liveWebView == nil, "办好了：挪到「已完成」，阅读区收起，卡片里的画布停掉")
    // 积木卡、第 2 张画布：点开看
    check(openRow("q4", s8), "点开「Q4 花钱节奏」")
    check(v8("q4")?.viewBlocksView?.shownBlockNames == ["stats", "line"] && v8("q4")?.canvasView == nil, "积木卡：stats + 折线，原生画（\(v8("q4")?.viewBlocksView?.shownBlockNames ?? [])）")
    check(v8("q4").map { $0.height(forWidth: 380) > 200 } ?? false, "积木卡有高度（\(Int(v8("q4")?.height(forWidth: 380) ?? 0))pt）")
}
fthen(0.3) {
    snapshotPair(s8, "3c_blocks")
    check(openRow("route2", s8), "点开「备选路线」")
    check(st8("route2")?.canvasLimited == true && cv8("route2") == nil && v8("route2")?.viewBlocksView?.showsAlt == true,
          "同一次回复的第 2 张画布：不开网页，只显示 alt")
    check(visibleTexts(in: s8.rail.window).contains("平时走沙河绿道，11 km，约 45 分钟"), "卡片上写的是它的 alt")
    let h = agent8.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("route2「备选路线」") && h.contains("一次最多 1 张画布"), "账本：多出来的画布告诉 Agent「一次最多 1 张画布」（\(h.prefix(120))…）")
    // 第二轮：画布没过 → 交回改
    agent8.appendUser("把报销流程也画成图")
    agent8.setRunning(true)
    buf8 = ""
    say8("报销分 4 步，财务审核最慢。" + block(canvas8("flow", "报销流程", flowSVG("v1") + BAD_SCRIPT, height: 180, alt: "填单 → 主管 → 财务 → 打款，财务最慢")))
}
fthen(0.2) {
    // 没点开的图还没载、也没查：点开才查
    check(marks("flow", s8).contains(.fresh("新")) && s8.sentLog.last?.contains("（id: flow）") != true, "流程图在清单里标「新」")
    check(openRow("flow", s8), "点开流程图")
}
fwait("流程图自检没过、交回 Agent 改") { cv8("flow")?.state == .waitingFix && s8.sentLog.last?.hasPrefix("【画布自检】") == true }
fthen(0.2) {
    let m = s8.sentLog.last ?? ""
    check(m.hasPrefix("【画布自检】你发的画布在") && m.contains("脚本报错") && m.contains("第 1 / 2 轮") && m.contains("视图卡「报销流程」（id: flow）"),
          "隐藏消息带上报告（reportText(round:of: 2)）、说清哪张（\(m.prefix(80))…）")
    check(msgs8.last == m, "走卡片按钮那条路（onCardAction）")
    check(!s8.handoffs.values.contains { $0.cardId == "flow" }, "不进自动重试那套（不等 status）")
    check(visibleTexts(in: s8.rail.window).contains("有问题，在改…"), "标题旁「有问题，在改…」")
    snapshotPair(s8, "3c_canvas_fixing")
    say8("改好了。" + block(canvas8("flow", "报销流程", flowSVG("v2"), height: 180, alt: "填单 → 主管 → 财务 → 打款，财务最慢")))
    agent8.setRunning(false)
}
fwait("改好的版本：接着查、过了出图") { cv8("flow")?.state == .shown }
fthen(1.0) {
    let c = cv8("flow")
    check(c?.progressLines.contains { $0.hasPrefix("改好了") } == true && c?.progressLines.contains { $0.hasPrefix("都对了") } == true,
          "进度：…交回去改 → 改好了 → … → 都对了（\(c?.progressLines.joined(separator: " → ") ?? "")）")
    check(s8.current.conclusion.hasPrefix("报销分 4 步") && !s8.current.conclusion.contains("改好了"), "结论还是原来那句（改画布回的那句不顶掉它）")
    check(c?.spec.html.contains("v2") == true, "显示的是改好的那版")
    canvas8Was = c
    check(openRow("q4", s8), "换读另一张")
}
fthen(1.0) {
    check(v8("flow") == nil && canvas8Was != nil && canvas8Was?.liveWebView == nil, "流程图没在读了：网页进程停掉")
    check(openRow("flow", s8), "再点开流程图")
}
fwait("再点开：用查过的 html 重新载入", 6) { cv8("flow")?.liveWebView != nil && cv8("flow")?.state == .shown }
fthen(0.3) {
    check(cv8("flow")?.progressLines.isEmpty == true && cv8("flow")?.spec.html.contains("v2") == true, "不再自检（\(cv8("flow")?.progressLines.joined(separator: " → ") ?? "-")）")
    clickCanvas8("flow", "svg", "在画布里点一下（在操作）")
}
fthen(0.4) {
    check(s8.isOperated("flow", st8("flow")!) && st8("flow")?.seenVersion ?? 0 >= 1, "正读着、刚点过：算在操作，也算看过")
    say8(block(canvas8("flow", "报销流程", flowSVG("v3"), height: 180, alt: "填单 → 主管 → 财务 → 打款，财务最慢（已标出卡点）")))
}
fthen(0.15) {
    check(cv8("flow")?.spec.html.contains("v2") == true && cv8("flow")?.state == .shown && st8("flow")?.pendingCard == nil,
          "新版先在离屏查：旧的照样显示，还没挂「有更新」")
}
fwait("新版查过 → 你在操作：挂「有更新 · 换上」") { st8("flow")?.pendingCard != nil }
fthen(0.2) {
    check(v8("flow")?.pendingBarText?.hasPrefix("有更新") == true && cv8("flow")?.spec.html.contains("v2") == true,
          "顶上「有更新 · 换上」，手指底下的旧画布不动（\(v8("flow")?.pendingBarText ?? "-")）")
    snapshotPair(s8, "3c_canvas_pending")
    check(press("换上", in: s8.rail.window), "点「换上」")
}
fthen(0.2) {
    check(cv8("flow")?.spec.html.contains("v3") == true && cv8("flow")?.state == .shown && st8("flow")?.pendingCard == nil,
          "换上新版：不再自检，载完淡过去")
}
fwait("新版的网页载完", 6) { cv8("flow")?.liveWebView != nil }
fthen(1.3) {
    // 新版没过：照样交回改，旧的留着
    say8(block(canvas8("flow", "报销流程", BLANK_HTML, height: 180, alt: "填单 → 主管 → 财务 → 打款")))
}
fwait("新版没过自检 → 交回改") { s8.sentLog.last?.contains("画出来是空白") == true }
fthen(0.2) {
    let m = s8.sentLog.last ?? ""
    check(m.contains("（id: flow）") && m.contains("第 1 / 2 轮") && cv8("flow")?.spec.html.contains("v3") == true && cv8("flow")?.state == .shown,
          "隐藏消息交回改，旧的（v3）照样显示")
    say8("改好了。" + block(canvas8("flow", "报销流程", flowSVG("v4"), height: 180, alt: "填单 → 主管 → 财务 → 打款")))
}
fwait("改好的新版查过 → 正读着：挂「有更新 · 换上」") { st8("flow")?.pendingCard != nil }
fthen(0.2) {
    check(cv8("flow")?.spec.html.contains("v3") == true && press("换上", in: s8.rail.window), "点「换上」")
}
fwait("改好的新版换上") { cv8("flow")?.spec.html.contains("v4") == true && cv8("flow")?.liveWebView != nil }
fthen(0.8) {
    check(st8("flow")?.changes.contains { $0.key == "说明" || $0.key == "图" } == true, "看过的卡：换上、标「刚更新 · 改了啥」")
    check(cv8("flow")?.state == .shown, "换上的那版不再查")
    agent8.setRunning(false)
    check(press("放大画布", in: s8.rail.window), "点 ⤢ 放大")
}
fwait("放大的那份载完", 6) { s8.enlarge?.canvas?.state == .shown }
fthen(1.0) {
    let e = s8.enlarge
    let r = e?.blockRectCG ?? .zero
    check(e?.isOpen == true && e?.window.isVisible == true && r.width <= AgentCanvasEnlarge.maxWidth + 32 + 1 && r.width > 400, "放大：浮起来一块（\(Int(r.width))×\(Int(r.height))）")
    check(e?.canvas?.progressLines.isEmpty == true && (e?.canvas?.canvasHeight ?? 0) > 300, "同一份画布、不再自检、按比例放大（高 \(Int(e?.canvas?.canvasHeight ?? 0))pt）")
    check(s8.blockRectsCG().contains { $0 == r } && s8.hits(CGPoint(x: r.midX, y: r.midY)), "放大的那块也算卡片（点了不收起、触摸转给它）")
    if let w = e?.window, let cv = w.contentView, let rep = cv.bitmapImageRepForCachingDisplay(in: cv.bounds) {
        let fx = allViews(cv).compactMap { $0 as? NSVisualEffectView }.filter { !$0.isHidden }
        fx.forEach { $0.isHidden = true }
        let covered = e?.canvas?.beginSnapshot() ?? false
        cv.cacheDisplay(in: cv.bounds, to: rep)
        if covered { e?.canvas?.endSnapshot() }
        fx.forEach { $0.isHidden = false }
        let img = NSImage(size: cv.bounds.size, flipped: true) { rr in
            NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.19, blue: 0.31, alpha: 1), NSColor(srgbRed: 0.26, green: 0.17, blue: 0.27, alpha: 1)])?.draw(in: rr, angle: 90)
            rep.draw(in: rr, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        writePNG(img, "3c_enlarge")
    }
    s8.handleEscape()
}
fthen(0.3) {
    check(s8.enlarge?.isOpen == false && s8.enlarge?.window.isVisible == false && !s8.window.isVisible == false, "Esc：收起放大的（卡片还在）")
    check(press("放大画布", in: s8.rail.window), "再放大一次")
}
fthen(0.4) {
    check(s8.enlarge?.isOpen == true, "又放大了")
    check(press("放大画布", in: s8.rail.window), "再点 ⤢")
}
fthen(0.3) {
    check(s8.enlarge?.isOpen == false, "再点 ⤢：收起")
    check(press("放大画布", in: s8.rail.window), "再放大一次")
}
fthen(0.4) {
    // 点外面：走应用的事件分发（本地监听收得到）
    if let w = s8.rail.window as NSWindow?, let e = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 4, y: 4), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
        NSApp.sendEvent(e)
        if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 4, y: 4), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) { NSApp.sendEvent(up) }
    }
}
fthen(0.3) {
    check(s8.enlarge?.isOpen == false, "点外面：收起")
    // 第三轮：两轮都不行 → 图没画成 · 再画一次
    agent8.appendUser("出差行程也画一下")
    agent8.setRunning(true)
    buf8 = ""
    say8("周三去上海，见两个客户。" + block(canvas8("trip", "出差行程", flowSVG("t1") + BAD_SCRIPT, height: 180, alt: "周三上海：10:30 客户 A，15:00 客户 B")))
}
fthen(0.3) { check(openRow("trip", s8), "点开行程图") }
fwait("行程图第 1 轮没过") { cv8("trip")?.state == .waitingFix && s8.sentLog.last?.contains("（id: trip）") == true }
fthen(0.2) {
    check(s8.sentLog.last?.contains("第 1 / 2 轮") == true, "第 1 / 2 轮")
    say8("改好了。" + block(canvas8("trip", "出差行程", BLANK_HTML, height: 180, alt: "周三上海：10:30 客户 A，15:00 客户 B")))
}
fwait("行程图第 2 轮也没过") { s8.sentLog.last?.contains("第 2 / 2 轮") == true && cv8("trip")?.state == .waitingFix }
fthen(0.2) {
    say8(block(canvas8("trip", "出差行程", BLANK_HTML + "<!-- 2 -->", height: 180, alt: "周三上海：10:30 客户 A，15:00 客户 B")))
    agent8.setRunning(false)
}
fwait("两轮都不行 → 图没画成") { if case .failed? = cv8("trip")?.state { return true } else { return false } }
fthen(0.3) {
    let n = s8.sentLog.count
    check(hasButton("再画一次", in: s8.rail.window) && visibleTexts(in: s8.rail.window).contains { $0.hasPrefix("图没画成") }, "「图没画成 · 再画一次」，不硬给、也不拿 alt 顶上")
    check(st8("trip")?.canvasNote == "画布没画成", "账本记一笔：画布没画成")
    snapshotPair(s8, "3c_canvas_failed")
    check(press("再画一次", in: s8.rail.window), "点「再画一次」")
    check(s8.sentLog.count == n + 1 && s8.sentLog.last?.hasPrefix("【画布自检】重画：视图卡「出差行程」（id: trip）的画布上次没画成") == true,
          "再要一版：一条隐藏消息（\(s8.sentLog.last?.prefix(50) ?? "-")…）")
    check(cv8("trip")?.retryBusy == true, "按钮转圈等新的一版")
    say8("重画了。" + block(canvas8("trip", "出差行程", flowSVG("t2"), height: 180, alt: "周三上海：10:30 客户 A，15:00 客户 B")))
    agent8.setRunning(false)
}
fwait("重画的那版：从头查、过了出图") { cv8("trip")?.state == .shown }
fthen(0.8) {
    check(cv8("trip")?.round == 0 && st8("trip")?.canvasNote == nil, "轮数从头算；「没画成」的记号去掉")
    snapshotPair(s8, "3c_canvas_redrawn")
    let views = ["q4", "route2", "flow", "trip"].compactMap { s8.rail.canvasView(for: $0) }
    check(press("关闭", in: s8.window), "关闭")
    later(0.5) {
        check(views.allSatisfy { $0.liveWebView == nil } && s8.enlarge?.isOpen != true, "关卡片：所有画布停掉（\(views.count) 张）")
    }
}
fthen(0.7) {}
// 旧排法才有的：摞起时新到的图在最上面、翻走停掉翻回再载、摊开两列画布变窄、指针停在画布上算在操作
fthen(0.4) {
    inOldRail = true
    msgs8 = []
    buf8 = ""
    agent8 = oldRail { panel.openAgentCard(question: "把报销流程画成图", near: CGPoint(x: vis.midX - 260, y: vis.minY + 110), agentName: "Codex", appBundleID: "com.apple.iWork.Numbers") }
    s8.timing.hoverHold = 30
    agent8.setRunning(true)
    say8("报销分 4 步，财务审核最慢。" + block(Q4_8) + block(RES("memo", "备忘", "带发票")))
}
fthen(1.7) {
    say8(block(canvas8("flow", "报销流程", flowSVG("v2"), height: 180, alt: "填单 → 主管 → 财务 → 打款，财务最慢")))
    agent8.setRunning(false)
}
fwait("流程图查过、出图") { cv8("flow")?.state == .shown }
fthen(1.0) {
    flowCheckRows = cv8("flow")?.progressLines.count ?? 0
    check(s8.rail.pileTopID == "flow", "结果卡 3 张 → 摞起，新到的流程图在最上面")
    snapshotPair(s8, "3c_pile")
    check(press("第 1 张", in: s8.rail.window), "摞里翻到别的一张")
}
fthen(1.0) {
    let c = cv8("flow")
    check(c?.parked == true && c?.liveWebView == nil && c?.state == .shown, "流程图压到下面看不见了：网页进程停掉，留着截图")
    check(press("第 3 张", in: s8.rail.window), "翻回来")
}
fwait("翻回来：用查过的 html 重新载入", 6) { cv8("flow")?.liveWebView != nil && cv8("flow")?.parked == false }
fthen(0.3) {
    check(cv8("flow")?.state == .shown && cv8("flow")?.progressLines.count == flowCheckRows, "不再自检（进度没变）")
    check(press("摊开", in: s8.rail.window), "栏头点「摊开」")
}
fthen(1.0) {
    if s8.rail.isTwo {
        check(v8("flow")?.width == 340 && cv8("flow").map { abs($0.width - 308) < 0.5 } == true && s8.rail.innerBlocks.contains { $0 === v8("flow") },
              "两列：视图卡在里面那列（340），画布跟着变窄（\(Int(cv8("flow")?.width ?? 0))pt）")
        check(v8("q4")?.viewBlocksView.map { abs($0.width - 308) < 0.5 } == true, "积木也跟着变窄")
        check(cv8("flow")?.state == .shown, "换宽度不重查")
    } else {
        log("⚠︎ 屏幕不够宽，摊开没变两列：只查一列")
    }
    snapshotPair(s8, "3c_two_column")
    // 在操作：指针在画布上、在里面点了一下
    hover8("flow", true)
    clickCanvas8("flow", "svg", "在画布里点一下（在操作）")
}
fthen(0.4) {
    check(s8.hoverHolds("flow") && st8("flow")?.seenVersion ?? 0 >= 1, "指针在画布上、刚点过：算在操作，也算看过")
    CursorHider.isHidden = true          // 随航触摸：指针藏着，但手指刚在画布里点过
    check(!s8.hoverHolds("flow") && s8.isOperated("flow", st8("flow")!), "指针被触摸藏起来时：在画布里刚点过 / 拖过照样算在操作")
    CursorHider.isHidden = false
    hover8("flow", false)
    s8.timing.hoverHold = 0.6            // 不操作了：0.6 秒后不再算在操作
}
fthen(1.3) {
    say8(block(canvas8("flow", "报销流程", flowSVG("v4"), height: 180, alt: "填单 → 主管 → 财务 → 打款")))
}
fwait("新版查过 → 你没在操作：原地换上") { cv8("flow")?.spec.html.contains("v4") == true }
fthen(0.5) {
    check(press("关闭", in: s8.window), "关闭")
    inOldRail = false
}
fthen(0.5) {}

// 收尾时工具后面没写字：整段当结论
var agent5: AgentCard!
then(0.4) {
    agent5 = panel.openAgentCard(question: "明天有会吗", near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex")
    agent5.setRunning(true)
    agent5.setMessage("明天上午 10 点有周会，我再确认一下有没有改。")
    agent5.upsertTool(id: "x1", title: "读日历：明天", kind: .read, status: "completed", detail: nil)
}
then(0.3) {
    check(agent5.impl.conclusion.isHidden && agent5.impl.process.currentSub == "明天上午 10 点有周会，我再确认一下有没有改。", "跑着时：工具前的话在过程块灰字里")
    agent5.setRunning(false)
}
then(0.3) {
    check(!agent5.impl.conclusion.isHidden && agent5.impl.current.conclusion.hasPrefix("明天上午 10 点有周会"), "收尾时工具后面没写字：整段当结论")
    check(press("关闭", in: agent5.impl.window), "关闭")
}

// TapKite 自己办的按钮（tapkite://）：后台整理汇报卡那样的清单，点「不用了」→ 那一行了结（变淡、划掉、结果 + 撤销）、接着办还能点 →
// 撤销 → 再点 → 「接着办」没办成写原因 → 同一份记录在别处（AICardSet，像设置页）点了，卡片当场跟上 → 存下来、另开一张按记录放回：还是了结的样子
var agent9: AgentCard!
var s9: AgentCardShell { agent9.impl }
let demoConv = UUID(uuidString: "6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B")!, demoConv2 = UUID(uuidString: "0A1B2C3D-4E5F-4061-8273-94A5B6C7D8E9")!
func carry9(_ title: String, _ id: UUID) -> String {
    #"{"title":"\#(title)","sub":"做到一半断了","actions":[{"title":"接着办","do":"open","url":"\#(AICardProtocol.conversationLink(id))"},{"title":"不用了","do":"open","style":"tertiary","url":"\#(AICardProtocol.dismissLink(id))"}]}"#
}
let report9 = "整理好了，还有 3 件没办完。\n\n```tapkite\n" + #"{"id":"dream-pending","type":"list","title":"断在半路的","rows":["#
    + carry9("整理下载文件夹", demoConv) + "," + carry9("给博客换主题", demoConv2) + "," + carry9("备份周末的照片", demoGone) + "]}\n```\n"
func notYet9() -> Int { allViews(s9.rail.window.contentView!).filter { $0.accessibilityRole() == .button && $0.accessibilityLabel() == "不用了" }.count }
then(0.4) {
    agent9 = panel.openAgentCard(question: "后台整理", near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex")
    s9.conversationKey = demoConv.uuidString
    agent9.setRunning(true)
    agent9.setMessage(report9)
    agent9.setRunning(false)
}
then(0.4) {
    check(s9.rail.folder.rowIDs == ["dream-pending"] && openRow("dream-pending", s9), "清单里点开「断在半路的」")
    check(notYet9() == 3, "三行都有「不用了」")
    check(press("不用了", in: s9.rail.window), "点第一行的「不用了」")
}
then(0.3) {
    check(demoDismissed == [demoConv] && s9.current.states["dream-pending"]?.rowSettled(0) == true, "交给 TapKite 自己办了一次，那一行记成了结")
    check(notYet9() == 2 && hasButton("撤销", in: s9.rail.window) && visibleTexts(in: s9.rail.window).contains("不再提醒"), "那一行：结果「不再提醒」+「撤销」，按钮拿掉")
    check(s9.current.states["dream-pending"]?.usedAt == nil && place("dream-pending", s9) == .now && s9.rail.folder.readingID == "dream-pending", "结果卡不收走（别的行还要看）")
    snapshot(s9.rail.window, "links_settled")
    check(press("撤销", in: s9.rail.window), "点「撤销」")
}
then(0.3) {
    check(demoUndismissed == [demoConv] && notYet9() == 3 && s9.current.states["dream-pending"]?.links.isEmpty == true, "撤销了：回到三行都能点")
    check(press("不用了", in: s9.rail.window), "再点一次「不用了」")
}
then(0.3) {
    check(demoDismissed == [demoConv, demoConv] && notYet9() == 2, "撤销以后再点：又办了一次")
    // 第三行的「接着办」：记录不在了
    let lastGo = allViews(s9.rail.window.contentView!).filter { $0.accessibilityRole() == .button && $0.accessibilityLabel() == "接着办" }.last
    check(lastGo?.accessibilityPerformPress() == true, "点第三行的「接着办」")
}
then(0.3) {
    check(s9.current.states["dream-pending"]?.links["r2:0"]?.kind == .failed && visibleTexts(in: s9.rail.window).contains("那份对话的记录已经不在了"),
          "没办成：行里写原因、不了结")
    // 同一份记录在别处（像设置页那样只凭记录画的一组卡）点了第二行的「不用了」：卡片当场跟上
    let elsewhere = AICardSet(cards: [s9.current.cards["dream-pending"]!], records: [:], conversation: demoConv.uuidString)
    check(elsewhere.press("dream-pending", key: "r1:1", action: s9.current.cards["dream-pending"]!.rows[1].actions[1]), "别处点第二行的「不用了」")
    check(s9.current.states["dream-pending"]?.rowSettled(1) == true, "对话卡片的状态跟上")
}
then(0.3) {
    check(notYet9() == 1, "对话卡片上第二行也换成了结果")
    snapshot(s9.rail.window, "links_synced")
    // 存下来（对话记录里的那份）、关掉，另开一张按记录放回
    let recs = s9.cardStateRecords()
    check(recs["0/dream-pending"]?.links?.count == 3, "结果记进卡片状态（两行了结 + 一行没办成）")
    check(press("关闭", in: s9.window), "关闭")
    agent9 = panel.openAgentCard(question: "后台整理", near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex")
    agent9.setMessage(report9)
    agent9.restoreCardStates(recs)
}
then(0.4) {
    check(openRow("dream-pending", s9), "再点开它")
    check(notYet9() == 1 && s9.current.states["dream-pending"]?.rowSettled(0) == true && s9.current.states["dream-pending"]?.rowSettled(1) == true,
          "按记录重新打开：点过的两行还是了结的样子")
    // 前面办过：第一行两次（中间撤销过）、别处点的第二行一次；这次是第三行
    check(press("不用了", in: s9.rail.window) && demoDismissed == [demoConv, demoConv, demoConv2, demoGone], "还能点的那行照常办")
    let n = demoDismissed.count
    _ = s9.current.cards["dream-pending"].map { c in AICardLinks.press(card: c, state: s9.current.states["dream-pending"]!, key: "r0:1", action: c.rows[0].actions[1],
                                                                     perform: { AgentCardShell.performOpen(.tapkite($0), $1) }) { _ in } }
    check(demoDismissed.count == n, "了结过的再点也不再办")
    check(press("关闭", in: s9.window), "关闭")
}
// 同一份三轮、带更正卡的记录（CardProtocolTests 里那份）：照 AgentConversations.continueConversation 的做法让真的外壳重放，
// 卡片栏的先后（最上面的、一摞、结果卡）和只凭记录取的（AICardReplay.replay，设置页 / 日报用）一致
let replayTheme = #"{"id":"theme","type":"choice","title":"博客主题选哪个","options":[{"title":"浅色"},{"title":"深色"}]"#
let replayTurns: [AICardReplay.Turn] = [
    .init(user: true, text: "帮我整理下载文件夹，再给博客换个主题"),
    .init(user: false, text: "先列出来了。\n\n```tapkite\n" + #"""
    [{"id":"clean","type":"confirm","title":"删掉 30 个旧安装包？","actions":[{"title":"删掉","do":"agent","style":"primary"},{"title":"先留着","do":"agent"}]},
     {"id":"theme","type":"choice","title":"博客主题选哪个","options":[{"title":"浅色"},{"title":"深色"}]},
     {"id":"scan","type":"object","title":"下载文件夹","rows":[{"title":"共 412 个文件","sub":"3.2 GB"}]},
     {"id":"tmp","type":"object","title":"临时统计","rows":[{"title":"还在算"}]}]
    """# + "\n```\n\n```tapkite\n"
        + #"{"op":"resolve","id":"theme","pick":2,"line":"对话里定的：深色"}"# + "\n```\n\n```tapkite\n"
        + replayTheme + #","body":"深色版缺代码高亮，要补"}"# + "\n```\n\n```tapkite\n"
        + #"{"op":"drop","id":"tmp","why":"算完了"}"# + "\n```\n\n```tapkite\n"
        + replayTheme + #","body":"深色版缺代码高亮，补上了"}"# + "\n```"),
    // 第 1 轮进行中点过「好」（记在卡片状态里，原文里没有）、Agent 回报（不带按钮 key）又更新：当时出了更正卡 weekend-fix
    .init(user: true, text: "主题我再想想，周末的安排先帮我盯着"),
    .init(user: false, text: "好，盯着。\n\n```tapkite\n" + #"""
    [{"id":"weekend","type":"confirm","title":"等朋友回消息确认周末的安排","body":"回了就提醒你","actions":[{"title":"好","do":"agent","style":"primary"}]},
     {"id":"scan","type":"object","title":"下载文件夹","rows":[{"title":"共 380 个文件","sub":"2.9 GB"}]},
     {"op":"status","id":"weekend","ok":true,"line":"已设好提醒"},
     {"id":"weekend","type":"confirm","title":"等朋友回消息确认周末的安排","body":"朋友回了：周六下午","actions":[{"title":"好","do":"agent","style":"primary"}]}]
    """# + "\n```"),
    .init(user: true, text: "深色吧"),
    .init(user: false, text: "换成深色了。\n\n```tapkite\n" + #"""
    [{"op":"resolve","id":"theme","pick":"深色","line":"对话里定的：深色"},
     {"op":"close","id":"scan","line":"整理完了"},
     {"id":"theme","type":"choice","title":"博客主题选哪个","body":"已换成深色","options":[{"title":"浅色"},{"title":"深色"}]},
     {"id":"backup","type":"confirm","title":"备份周末的照片？","actions":[{"title":"备份","do":"agent","style":"primary"}]},
     {"id":"note","type":"object","title":"这次清掉的","rows":[{"title":"旧安装包 30 个"}]}]
    """# + "\n```"),
]
let replayStates: [String: AICardStateRecord] = {
    func rec(_ f: (AICardState) -> Void) -> AICardStateRecord { let s = AICardState(); f(s); return AICardStateRecord(s) }
    let used = rec { $0.done = ["a0"]; $0.usedAt = Date(timeIntervalSince1970: 1_700_000_000); $0.usedLine = "已删掉" }
    let picked = rec { $0.selected = 0 }, folded = rec { $0.collapsed = true }
    let weekend = rec { $0.done = ["a0"]; $0.usedAt = Date(timeIntervalSince1970: 1_700_000_100); $0.usedLine = "已设好提醒"; $0.statusLine = "已设好提醒"
        $0.stale = true; $0.fixedBy = ("weekend-fix", 1) }
    return ["0/clean": used, "0/scan": folded, "0/theme-fix": picked, "1/theme-fix": picked, "1/weekend": weekend, "2/note": folded]
}()
func openReplay9() {
    agent9 = panel.openAgentCard(question: replayTurns[0].text, near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex")
    // 和 AgentConversations.continueConversation 同一个入口
    agent9.replay(replayTurns.map { AgentReplayTurn(user: $0.user, text: $0.text) }, states: replayStates)
}
// 卡片夹：清单里还算数的那几张和只凭记录取的是同样几张（先后各按各的：清单按到的先后，只凭记录取的按旧排法一摞的先后）
then(0.4) { openReplay9() }
then(0.6) {
    let pure = AICardReplay.replay(replayTurns, states: replayStates)
    let live = nowRows(s9)
    check(Set(live) == Set(pure.cards.map(\.id)) && live.count == pure.cards.count, "清单「现状」里的 \(live) 和只凭记录取的 \(pure.cards.map(\.id)) 是同样几张（含更正卡 weekend-fix）")
    check(live.prefix(3).allSatisfy { place($0, s9) == .waiting } && live.last == "note", "等你拍板的在前，结果卡在后")
    check(place("clean", s9) == .decided && place("weekend", s9) == .withdrawn && place("theme", s9) != nil, "拍过板的在「已完成」，过时的在「撤回的」")
    check(s9.rounds.count == 3 && s9.rounds[0].alias["theme"] == "theme-fix" && s9.rounds[1].order.contains("weekend-fix"), "外壳里也出了更正卡 theme-fix、weekend-fix")
    check(pure.cards.allSatisfy { c in s9.current.cards[c.id] == c }, "每张卡的内容也一样（最后一版）")
    check(pure.records.allSatisfy { id, r in s9.current.states[id].map(AICardStateRecord.init) == r }, "状态也一样")
    check(press("关闭", in: s9.window), "关闭")
}
then(0.4) {
    inOldRail = true
    oldRail { openReplay9() }
}
then(0.6) {
    let m = s9.railModel()
    let shell = m.top.map(\.id) + (m.deck?.cards.map(\.id) ?? []) + m.results.map(\.id)
    let pure = AICardReplay.replay(replayTurns, states: replayStates)
    check(shell == pure.cards.map(\.id), "真的外壳重放出来的卡片栏 \(shell) 和只凭记录取的 \(pure.cards.map(\.id)) 一样（含更正卡 weekend-fix）")
    check(s9.rounds.count == 3 && s9.rounds[0].alias["theme"] == "theme-fix" && s9.rounds[1].order.contains("weekend-fix"), "外壳里也出了更正卡 theme-fix、weekend-fix")
    check(s9.rounds[1].cards["weekend"]?.body == "回了就提醒你" && s9.rounds[1].cards["weekend-fix"]?.body == "朋友回了：周六下午" && s9.rounds[1].states["weekend"]?.stale == true,
          "一轮进行中点过按钮又被更新的 weekend：重放出更正卡（照记录），过时的那张还是拍板时那一版")
    check(pure.cards.allSatisfy { c in s9.current.cards[c.id] == c }, "每张卡的内容也一样（最后一版）")
    check(pure.records.allSatisfy { id, r in s9.current.states[id].map(AICardStateRecord.init) == r }, "状态也一样")
    check(press("关闭", in: s9.window), "关闭")
    inOldRail = false
}
// 卡多的一份（像日报：1 张要你拍板的 + 11 张结果卡）：你打字接着问 → 最多带 8 张，结果卡下面一行「还有 4 张留在上一轮」，
// 点「拿回来」放回卡片栏、记进状态，按记录重新打开还在这一轮；点卡片按钮另开的一轮全部带过去
let manyReport = "整理好了。\n\n```tapkite\n[" + ([#"{"id":"d1","type":"confirm","title":"D1","actions":[{"title":"好","do":"agent","style":"primary"}]}"#]
    + (1...11).map { #"{"id":"r\#($0)","type":"object","title":"R\#($0)","rows":[{"title":"x"}]}"# }).joined(separator: ",") + "]\n```"
let many9 = [AgentReplayTurn(user: true, text: "日报"), AgentReplayTurn(user: false, text: manyReport), AgentReplayTurn(user: true, text: "第三件怎么回事")]
var sent9: [String] = []
func openMany9() {
    agent9 = panel.openAgentCard(question: "日报", near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex")
    agent9.setRunning(true)
    agent9.setMessage(manyReport)
    agent9.setRunning(false)
}
// 卡片夹：没带过来的那 4 张不藏起来，还在清单「之前几轮」里；点开哪张就把哪张拿回这一轮（按钮才按得动）
then(0.4) { openMany9() }
then(0.5) {
    check(nowRows(s9) == ["d1"] + (1...11).map { "r\($0)" } && s9.rail.folder.readingID == "d1", "只有一轮：12 张都在「现状」，要你拍板的在最上面、自己点开")
    agent9.appendUser("第三件怎么回事")
}
then(0.5) {
    check(s9.rounds.count == 2 && s9.current.carried.count == AICardReplay.carryMax, "你打字开的一轮：带 8 张（\(s9.current.carried.count)）")
    check(Set(nowRows(s9)) == Set(["d1"] + (1...11).map { "r\($0)" }) && ["r1", "r8", "r9", "r10", "r11"].allSatisfy { isEarlier($0, s9) == true }, "12 张一张没少，都归在「之前几轮」（\(nowRows(s9))）")
    check(s9.current.cards["r9"] == nil && openRow("r9", s9) && s9.current.cards["r9"] != nil && s9.current.carried.count == 9, "点开没带过来的 R9：拿回这一轮（\(s9.current.carried.count)）")
}
then(0.5) {
    let recs = s9.cardStateRecords()
    check(recs["0/r9"]?.back == [1] && recs["1/r9"]?.back == [1] && recs["1/r1"]?.back == nil, "记进状态：拿回到第 1 轮（带过来的那几张不记）")
    check(press("关闭", in: s9.window), "关闭")
    agent9 = panel.openAgentCard(question: "日报", near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex")
    agent9.onCardAction = { sent9.append($0) }
    agent9.replay(many9, states: recs)
    check(AICardReplay.rounds(many9.map { AICardReplay.Turn(user: $0.user, text: $0.text) }, states: recs).last?.carried == s9.current.carried && s9.current.carried.count == 9,
          "按记录重新打开：拿回来的还在这一轮，和只凭记录重放出来带的一样（\(s9.current.carried.count) 张）")
}
then(0.5) {
    // 真的按卡片上的按钮（没在跑）：另开一轮，这一轮的全部带过去
    check(pressOn("d1", "好", s9), "点「好」")
}
then(0.5) {
    check(sent9.count == 1 && s9.rounds.count == 3 && s9.current.carried.count == 9 && s9.current.question.contains("D1"), "点卡片按钮开的一轮：9 张全部带过去（\(s9.current.carried.count)，\(s9.current.question)）")
    check(nowRows(s9).count == 12, "清单里还是 12 张（\(nowRows(s9).count)）")
    check(press("关闭", in: s9.window), "关闭")
}
// 旧排法：结果卡下面一行「还有 4 张留在上一轮」+「拿回来」
then(0.4) {
    inOldRail = true
    oldRail { openMany9() }
}
then(0.5) {
    check(s9.current.order.count == 12 && s9.railModel().leftBehind == nil, "只有一轮：12 张，没有留在上一轮的")
    agent9.appendUser("第三件怎么回事")
}
then(0.5) {
    let m = s9.railModel()
    check(s9.rounds.count == 2 && s9.current.carried.count == AICardReplay.carryMax, "你打字开的一轮：带 8 张（\(s9.current.carried.count)）")
    check(m.leftBehind == AgentRailModel.LeftBehind(count: 4, titles: ["R8", "R9", "R10", "R11"]),
          "卡片栏写「还有 4 张留在上一轮」（\(m.leftBehind.map { "\($0.count) 张 \($0.titles)" } ?? "没有")）")
    check(s9.rail.leftBehind.superview != nil && s9.rail.leftBehind.shownText.hasPrefix("还有 4 张留在上一轮"), "那一行画出来了")
    snapshot(s9.rail.window, "left_behind")
    check(press("把这 4 张拿回卡片栏", in: s9.rail.window), "点「拿回来」")
}
then(0.6) {
    check(s9.current.carried.count == 12 && s9.railModel().leftBehind == nil && s9.rail.leftBehind.superview == nil, "拿回来了：12 张都在这一轮，那一行收掉了")
    let recs = s9.cardStateRecords()
    check(recs["0/r9"]?.back == [1] && recs["1/r9"]?.back == [1] && recs["1/r1"]?.back == nil, "记进状态：拿回到第 1 轮（带过来的那几张不记）")
    // 按记录重新打开（和 AgentConversations.continueConversation 同一个入口）
    check(press("关闭", in: s9.window), "关闭")
    agent9 = oldRail { panel.openAgentCard(question: "日报", near: CGPoint(x: vis.minX + 260, y: vis.minY + 140), agentName: "Codex") }
    agent9.replay(many9, states: recs)
    check(AICardReplay.rounds(many9.map { AICardReplay.Turn(user: $0.user, text: $0.text) }, states: recs).last?.carried == s9.current.carried,
          "只凭记录重放出来带的卡和外壳一样（\(s9.current.carried.count) 张）")
}
then(0.5) {
    check(s9.rounds.count == 2 && s9.current.carried.count == 12 && s9.railModel().leftBehind == nil, "按记录重新打开：拿回来的还在第 1 轮")
    // 点卡片按钮另开的一轮（没在跑）：没换话题，全部带过去
    agent9.beginAgentRound(AICardReplay.actionLabel(card: "D1", action: "好"))
}
then(0.5) {
    check(s9.rounds.count == 3 && s9.current.carried.count == 12 && s9.railModel().leftBehind == nil, "点卡片按钮开的一轮：12 张全部带过去（\(s9.current.carried.count)）")
    check(press("关闭", in: s9.window), "关闭")
}
then(0.4) {
    inOldRail = false
    check(!panel.hasVisibleCard, "都收起了")
    // 第八张（视图卡）：按条件一步步等
    runFlow(0) {
        check(!panel.hasVisibleCard, "视图卡那张也收起了")
        // 最后：1 分钟规则 / 右上角（4a），再是主会话的锚、接着问、改成新对话（4b）
        runSteps(flow4, 0) {
            runSteps(flow4b, 0) {
                runSteps(flow5b, 0) {
                    runSteps(flow6, 0) {
                        runSteps(flowR, 0) {
                            log("其中【旧排法】的 \(oldRailChecks) 条：那份排法删掉时一起删")
                            log(failures.isEmpty ? "演示完成，全部检查通过" : "演示完成，失败 \(failures.count) 项：\(failures)")
                            exit(failures.isEmpty ? 0 : 1)
                        }
                    }
                }
            }
        }
    }
}

// ================= 4a：1 分钟规则、右上角胶囊（一主多副）、精简卡、琥珀、变淡 / 归档、拖出 / 拖回、任务面板、下一个等你的 =================
// 时间拨快：AgentShelf.now 加上 clockOffset，ff(秒) 往前拨再看一次（1 分钟规则、设置里的 10 / 30 分钟都按真的值算）
var flow4: [FlowStep] = []
func g4(_ d: TimeInterval, _ b: @escaping () -> Void) { flow4.append(.pause(d, b)) }
func w4(_ what: String, _ timeout: TimeInterval = 6, _ cond: @escaping () -> Bool) { flow4.append(.wait(what, timeout, cond)) }
func runSteps(_ list: [FlowStep], _ i: Int, done: @escaping () -> Void) {
    guard i < list.count else { done(); return }
    switch list[i] {
    case .pause(let d, let b):
        later(d) { b(); runSteps(list, i + 1, done: done) }
    case .wait(let what, let timeout, let cond):
        let start = Date()
        func poll() {
            if cond() { log("… 等到了：\(what)（\(String(format: "%.1f", Date().timeIntervalSince(start))) 秒）"); runSteps(list, i + 1, done: done); return }
            if Date().timeIntervalSince(start) > timeout { check(false, "等到：\(what)（\(Int(timeout)) 秒内没等到）"); runSteps(list, i + 1, done: done); return }
            later(0.05, poll)
        }
        poll()
    }
}

var clockOffset: CFTimeInterval = 0
/// 测试里的指针（CG；nil = 不在胶囊架上）：胶囊架按它判断指针停在哪个圆点上，不跟着真的鼠标走
var pointer4: CGPoint?
var shelf: AgentShelf { panel.shelf }
/// 往前拨 s 秒，马上看一次
func ff(_ s: TimeInterval) { clockOffset += s; shelf.tick() }
var stops4: [String] = []
var reopened4: [String] = []
var actions4: [String] = []
var cards4: [String: AgentCard] = [:]
func open4(_ q: String, at p: CGPoint? = nil, app: String? = "com.apple.mail", window: CGWindowID? = nil, running: Bool = true) -> AgentCard {
    let c = panel.openAgentCard(question: q, near: p ?? CGPoint(x: vis.minX + 340, y: vis.minY + 240), agentName: "Codex", appBundleID: app, originWindow: window)
    c.onStop = { [weak c] in stops4.append(q); c?.setRunning(false) }      // 会话停下：这一轮结束
    c.onReopen = { reopened4.append(q) }
    c.onCardAction = { actions4.append($0) }
    if running { c.setRunning(true) }
    cards4[q] = c
    return c
}
func far4() -> CGPoint { CGPoint(x: vis.minX + 5, y: vis.maxY - 5) }
/// 在窗口上滚一下（随航转来的滚动也是这样到的）
func scroll4(_ w: NSWindow) {
    if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0), let e = NSEvent(cgEvent: cg) { w.sendEvent(e) }
}
func outside4() { panel.handleOutsideInteraction(at: far4()) }
func item4(_ c: AgentCard?) -> AgentShelfItem? { c.flatMap { shelf.item(for: $0.impl) } }
func mid4(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
func click4(_ it: AgentShelfItem?) { if let it, let w = it.window { mouseClick(w, at: center(it)) } }
/// 胶囊架从右往左：主题（「+N」写成 +N）
func order4(_ c: AgentCard) -> [String] {
    shelf.strip(for: c.impl)?.shownItems.map { $0.kind == .more ? "+\($0.count)" : ($0.conv?.topic ?? "?") } ?? []
}
func kinds4(_ c: AgentCard) -> [AgentShelfItem.Kind] { shelf.strip(for: c.impl)?.shownItems.map(\.kind) ?? [] }
func setPrefs4(fade: Int, archive: Int) {
    UserDefaults.standard.setVolatileDomain(["aiCardPileThreshold": 3, "aiCardRailSide": "auto", "aiCardColumnWidth": 0, "aiCardFadeMinutes": fade, "aiCardArchiveMinutes": archive],
                                            forName: UserDefaults.argumentDomain)
}
/// 几个窗口的内容按算好的位置（CG；锁屏时窗口服务器不挪窗口，不能用 window.frame）拼成一张图
/// （毛玻璃离屏画不出来：先藏起来，底下铺一层深色桌面）；crop 给了就只要那一块（CG）
func snapshotParts(_ parts: [(NSView, CGRect)], _ name: String, crop: CGRect? = nil) {
    guard let dir = snapshotDir, let first = parts.first else { return }
    let all = (crop ?? parts.map(\.1).reduce(first.1) { $0.union($1) }).insetBy(dx: -20, dy: -20)
    let reps: [(NSBitmapImageRep, CGRect)] = parts.compactMap { v, f in
        let fx = allViews(v).compactMap { $0 as? NSVisualEffectView }.filter { !$0.isHidden }
        fx.forEach { $0.isHidden = true }
        defer { fx.forEach { $0.isHidden = false } }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        v.cacheDisplay(in: v.bounds, to: rep)
        return (rep, f.offsetBy(dx: -all.minX, dy: -all.minY))
    }
    let img = NSImage(size: all.size, flipped: true) { r in
        NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.19, blue: 0.31, alpha: 1), NSColor(srgbRed: 0.26, green: 0.17, blue: 0.27, alpha: 1)])?.draw(in: r, angle: 90)
        for (rep, f) in reps { rep.draw(in: f, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        return true
    }
    guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}
/// 一张卡（中间一列 + 卡片栏）按算好的位置；offset：拖着时挪了多少
func shellParts(_ sh: AgentCardShell, offset d: CGPoint = .zero) -> [(NSView, CGRect)] {
    guard let cv = sh.window.contentView else { return [] }
    let cm = AgentShellMetrics.margin, rm = AgentRail.margin
    var out: [(NSView, CGRect)] = [(cv, CGRect(x: sh.columnFrameCG.minX - cm.left + d.x, y: sh.columnFrameCG.minY - cm.top + d.y, width: cv.bounds.width, height: cv.bounds.height))]
    if sh.rail.window.isVisible, let rv = sh.rail.window.contentView, let rf = sh.railFrameCG {
        out.append((rv, CGRect(x: rf.minX - rm.left + d.x, y: rf.minY - rm.top + d.y, width: rv.bounds.width, height: rv.bounds.height)))
    }
    return out
}
/// 胶囊架那一截（+ 展开着的那张卡、任务面板）
func snapshotShelf(_ name: String, with extra: AgentCardShell? = nil, panelToo: Bool = false) {
    guard snapshotDir != nil else { return }
    var parts: [(NSView, CGRect)] = shelf.allStrips.compactMap { s in s.window.contentView.map { ($0, s.frameCG) } }
    var crop: CGRect?
    for s in shelf.allStrips { for it in s.shownItems { let r = s.rectCG(of: it); crop = crop.map { $0.union(r) } ?? r } }
    if let e = extra {
        parts += shellParts(e)
        crop = crop.map { $0.union(e.occupiedFrameCG) } ?? e.occupiedFrameCG
    }
    if panelToo, let p = shelf.taskPanel, p.isOpen, let v = p.window.contentView {
        parts.append((v, p.frameCG))
        let m = AgentShelfMetrics.margin
        let b = p.frameCG.inset(by: NSEdgeInsets(top: m.top, left: m.left, bottom: m.bottom, right: m.right))
        crop = crop.map { $0.union(b) } ?? b
    }
    snapshotParts(parts, name, crop: crop?.insetBy(dx: -16, dy: -14))
}
extension CGRect {
    func inset(by e: NSEdgeInsets) -> CGRect { CGRect(x: minX + e.left, y: minY + e.top, width: width - e.left - e.right, height: height - e.top - e.bottom) }
}
let FAKE_WIN: CGWindowID = 4242
let FAKE_FRAME = CGRect(x: 160, y: 140, width: 640, height: 420)

g4(0.3) {
    log("—— 4a：1 分钟规则 / 右上角 ——")
    shelf.enabled = true
    AgentShelf.hoverHolds = false                // 真的指针刚好停在测试窗口上时别让 1 分钟规则停表
    AgentShelf.now = { CACurrentMediaTime() + clockOffset }
    AgentShelf.windowFrame = { $0 == FAKE_WIN ? FAKE_FRAME : nil }
    AgentShelf.pointer = { pointer4 }             // 真的鼠标正好停在右上角也不会让圆点展开
    shelf.timing = AgentShelfTiming()            // 真的值：1 分钟、8 秒倒计时线、设置里的分钟 = 60 秒（靠拨快时钟）
    setPrefs4(fade: 10, archive: 30)
    check(!panel.hasVisibleCard && shelf.convs.isEmpty, "开始时没有卡")
    // ① 1 分钟内答完：留在原处
    let a = open4("今天天气怎么样")
    a.setMessage("晴，25°C，下午有风。")
    a.setRunning(false)
}
g4(0.3) {
    let a = cards4["今天天气怎么样"]!
    ff(70)
    check(a.impl.dock == .float && a.impl.window.isVisible && a.impl.countdown == nil, "1 分钟内答完：过了 1 分钟也留在原处、没有倒计时线")
    check(shelf.allStrips.allSatisfy { $0.shownItems.isEmpty }, "右上角没有胶囊")
    check(!a.impl.hasOutstanding && a.impl.closeBlock.button.accessibilityLabel() == "关闭", "什么都办完了：关闭钮是「关闭」")
    outside4()
}
g4(0.3) {
    let a = cards4["今天天气怎么样"]!
    check(a.impl.isClosing, "什么都办完了：点别处关闭")
    check(shelf.recent.first?.topic == "今天天气怎么样", "关掉的进任务面板「最近」")
    // ② 在跑（只在想、没用工具：不算长任务）、满 1 分钟没碰 → 收到右上角
    let b = open4("整理这周的邮件", window: FAKE_WIN)
}
g4(0.3) {
    let b = cards4["整理这周的邮件"]!
    ff(55)
    let cd = b.impl.pill.countdownShown
    check(b.impl.dock == .float && cd > 0 && cd < 1, "在跑、快到 1 分钟：问题胶囊底边出现琥珀倒计时细线（还剩 \(String(format: "%.2f", cd))）")
    check(b.impl.closeBlock.button.accessibilityLabel() == "关闭" && !b.impl.minBlock.isHidden && b.impl.minBlock.button.accessibilityLabel() == "收到右上角",
          "在跑：顶上「–」收到右上角、「✕」关闭都在，意思不变")
    // 碰一下（在卡上滚一下，走窗口的事件分发）：从头算
    scroll4(b.impl.window)
    check(b.impl.countdown == nil, "碰一下（滚动）：倒计时线收起、从头算")
    ff(55)
    check(b.impl.dock == .float && b.impl.pill.countdownShown > 0, "碰过之后 55 秒：还在手边，倒计时线又出来")
    b.impl.capsule.field.onChange?()          // 打字
    check(b.impl.countdown == nil, "打字也算碰：从头算")
    ff(55)
    b.impl.capsule.onVoiceHold?(true)         // 按住说话
    b.impl.capsule.onVoiceHold?(false)
    check(b.impl.countdown == nil, "按住说话也算碰：从头算")
    ff(55)
    check(b.impl.dock == .float, "碰过之后 55 秒：还在手边")
    ff(6)
    check(b.impl.dock == .shelf, "满 1 分钟没碰：收到右上角")
}
w4("收拢、飞到右上角", 3) { cards4["整理这周的邮件"].map { !$0.impl.window.isVisible && (item4($0)?.alphaValue ?? 0) > 0.9 } ?? false }
g4(0.2) {
    let b = cards4["整理这周的邮件"]!
    let it = item4(b)
    // 带字的胶囊只留给等你的；只是在跑的收成圆点，彩虹环在转就看得出（指针停上去再展开）
    check(it?.kind == .dot && it?.showsText == false && it?.ring.ring == .run, "右上角是圆点、彩虹环在转")
    check(it?.topic == "整理这周的邮件" && it?.status.line == "正在思考…", "圆点展开时写的：主题 + 实时的这一步（\(it?.status.line ?? "-")）")
    if let it, let r = shelf.strip(for: b.impl)?.rectCG(of: it) { geomCheck(abs(r.maxX - (vis.maxX - 12)) < 1.5 && abs(r.minY - (vis.minY + 10)) < 1.5, "圆点在这块屏幕右上角（\(r)）") }
    // 胶囊架那条窗口和屏幕一样宽、盖着各窗口的标题栏：只有胶囊点得中，别处指针长按照常认成下面的窗口（真机：Safari 标题栏长按没反应）
    if let it, let s = shelf.strip(for: b.impl), let hit = s.window.contentHit {
        let r = s.rectCG(of: it)
        let gap = CGPoint(x: s.frameCG.minX + 200, y: r.midY)
        check(s.frameCG.contains(gap) && hit(mid4(r)) && !hit(gap), "胶囊架：胶囊上点得中，左边空着的地方点不中（穿到下面窗口的标题栏）")
    } else { check(false, "胶囊架窗口说得出哪儿点得中") }
    check(b.impl.window.contentHit?(mid4(b.impl.pillRectCG)) == false, "卡片收起来了：它的窗口哪儿都点不中")
    check(!b.impl.rail.window.isVisible && !b.impl.hits(mid4(b.impl.pillRectCG)), "卡片两个窗口都收起来了，不接点击")
    b.upsertTool(id: "t1", title: "读邮件：本周设计分享会", kind: .read, status: "completed", detail: nil)
    b.upsertTool(id: "t2", title: "查日历：本周空闲时间", kind: .search, status: "in_progress", detail: nil)
}
g4(0.4) {
    let b = cards4["整理这周的邮件"]!
    check(item4(b)?.status.line.hasPrefix("查日历：本周空闲时间") == true, "这一步换了：那一行跟着换（\(item4(b)?.status.line ?? "-")）")
    snapshotShelf("4a_capsule_running")
    // ③ 在跑时点了别处：立刻收到右上角
    _ = open4("把这页翻译成英文", app: "com.google.Chrome")
}
g4(0.4) {
    outside4()
    let c = cards4["把这页翻译成英文"]!
    check(c.impl.dock == .shelf, "运行中点了别处：立刻收到右上角（不等 1 分钟）")
}
w4("第二个胶囊落地", 3) { cards4["把这页翻译成英文"].map { !$0.impl.window.isVisible && (item4($0)?.alphaValue ?? 0) > 0.9 } ?? false }
g4(0.2) {
    let c = cards4["把这页翻译成英文"]!
    check(order4(c) == ["把这页翻译成英文", "整理这周的邮件"] && kinds4(c) == [.dot, .dot], "两个都在跑：都是圆点，新的在右边（\(order4(c))）")
    // ④ 在后台做完 → 胶囊原地展开成精简卡（不抢焦点）
    keyBefore4 = NSApp.keyWindow
    c.setMessage("翻好了，原文 2600 词，标题和小标题都译了。要我直接发给 Mia，还是先存草稿？术语表也按你上次的改过了。全文在下面的卡里，可以先看一遍。" + block(RES("tr", "City Cycling Guide", "英文稿 · 2600 词")) + block(RES("gl", "术语表", "12 条")))
    c.setRunning(false)
}
var keyBefore4: NSWindow?
func keyName4(_ w: NSWindow?) -> String {
    guard let w else { return "无" }
    if shelf.allStrips.contains(where: { $0.window === w }) { return "胶囊架" }
    for (t, c) in cards4 {
        if c.impl.window === w { return "「\(t)」中间一列" }
        if c.impl.rail.window === w { return "「\(t)」卡片栏" }
    }
    return "\(type(of: w)) \(ScreenGeometry.toCG(w.frame))"
}
g4(0.15) {
    let c = cards4["把这页翻译成英文"]!
    check(c.impl.dock == .expanded && c.impl.compact, "在后台做完：右上角展开精简卡")
    check(!c.impl.capsule.isHidden && c.impl.conclusion.peek == nil && c.impl.window.refusesKey, "精简卡：输入胶囊和完整回答都在，只是不抢键盘（\(c.impl.conclusion.peek ?? "-")）")
    check(!c.impl.window.isKeyWindow && !c.impl.rail.window.isKeyWindow && NSApp.keyWindow === keyBefore4,
          "精简卡不抢焦点（key：\(keyName4(NSApp.keyWindow)) / 之前 \(keyName4(keyBefore4))）")
    check(!c.impl.seen, "自己展开的不算看过")
}
w4("精简卡长出来", 3) { cards4["把这页翻译成英文"].map { $0.impl.window.isVisible && $0.impl.compact && !$0.impl.animBusy } ?? false }
g4(0.6) {
    let c = cards4["把这页翻译成英文"]!, b = cards4["整理这周的邮件"]!
    check(c.impl.rail.folder.rowIDs == ["tr", "gl"] && c.impl.rail.folder.readingID == nil && c.impl.compact, "精简卡：清单里两张都在，不自己点开（\(c.impl.rail.folder.rowIDs)）")
    geomCheck(abs(c.impl.columnFrameCG.maxX - (vis.maxX - 12)) < 1.5 && abs(c.impl.columnFrameCG.minY - (vis.minY + 10)) < 1.5, "展开在右上角（\(c.impl.columnFrameCG)）")
    if let rf = c.impl.railFrameCG { geomCheck(rf.maxX <= c.impl.columnFrameCG.minX, "右上角展开的卡片栏放左边") }
    if let r = item4(b)?.screenRectCG { geomCheck(r.maxX <= c.impl.occupiedFrameCG.minX - 7, "别的圆点排在展开的卡左边（\(r.maxX) / \(c.impl.occupiedFrameCG.minX)）") }
    snapshotShelf("4a_compact_card", with: c.impl)
    outside4()
}
g4(0.3) {
    let c = cards4["把这页翻译成英文"]!
    check(c.impl.dock == .expanded && c.impl.compact && !c.impl.isClosing, "精简卡：点别处不会让它消失")
    // 碰一下（真的鼠标点结论）→ 完整卡
    mouseClick(c.impl.window, at: center(c.impl.conclusion))
}
g4(0.4) {
    let c = cards4["把这页翻译成英文"]!
    check(!c.impl.compact && !c.impl.capsule.isHidden && c.impl.conclusion.peek == nil && c.impl.seen, "碰一下：变成完整卡（有输入胶囊、结论全文），算看过")
    check(c.impl.rail.folder.rowIDs == ["tr", "gl"], "完整卡：清单里两张都在（\(c.impl.rail.folder.rowIDs)）")
    // ⑤ 钉住的不受 1 分钟规则影响；另一个做完了不顶掉展开着的这张，在圆点上闪琥珀
    check(press("钉住", in: c.impl.window), "钉住右上角这张")
    _ = open4("帮我查下周三的航班", at: CGPoint(x: vis.minX + 300, y: vis.minY + 420))
}
g4(0.2) {
    ff(61)
    let c = cards4["把这页翻译成英文"]!, d = cards4["帮我查下周三的航班"]!
    check(d.impl.dock == .shelf, "在跑满 1 分钟：收到右上角")
    check(c.impl.dock == .expanded && c.impl.isPinned, "钉住的：1 分钟没碰也不收")
}
w4("航班那个胶囊落地", 3) { cards4["帮我查下周三的航班"].map { !$0.impl.animBusy && !$0.impl.window.isVisible } ?? false }
g4(0.2) {
    let d = cards4["帮我查下周三的航班"]!
    d.setMessage("找到 3 班，周三早上那班最合适。")
    d.setRunning(false)
}
g4(0.3) {
    let c = cards4["把这页翻译成英文"]!, d = cards4["帮我查下周三的航班"]!
    check(d.impl.dock == .shelf && shelf.isAmber(d.impl) && item4(d)?.ring.ring == .amber, "另一个做完了：不顶掉展开着的那张，在圆点上闪琥珀")
    check(c.impl.dock == .expanded && shelf.expanded === c.impl, "一次只展开一个")
    check(c.impl.nextWaiting?.topic == "帮我查下周三的航班" && c.impl.nextWaiting?.count == 1, "展开着的那张：「下一个等你的」指向它")
}
w4("「下一个等你的」露出来", 2) { cards4["把这页翻译成英文"].map { !$0.impl.nextRow.isHidden } ?? false }
g4(0.4) {
    let c = cards4["把这页翻译成英文"]!
    check(hasButton("下一个等你的：帮我查下周三的航班", in: c.impl.window), "输入胶囊上面一行「下一个等你的：帮我查下周三的航班」")
    let nr = ScreenGeometry.toCG(c.impl.window.convertToScreen(c.impl.nextRow.convert(c.impl.nextRow.bounds, to: nil)))
    let cp = ScreenGeometry.toCG(c.impl.window.convertToScreen(c.impl.capsule.convert(c.impl.capsule.bounds, to: nil)))
    geomCheck(nr.maxY <= cp.minY && nr.maxY >= cp.minY - 10, "那一行紧挨在输入胶囊上面（不跟着内容滚）")
    check(c.impl.hits(mid4(nr)), "那一行算卡片（触摸转给它）")
    snapshotShelf("4a_next_waiting", with: c.impl)
    check(press("下一个等你的：帮我查下周三的航班", in: c.impl.window), "点「下一个等你的」")
    let d = cards4["帮我查下周三的航班"]!
    check(c.impl.dock == .shelf && !c.impl.isPinned && d.impl.dock == .expanded && !d.impl.compact && d.impl.seen,
          "换：这张缩回圆点（取消钉住），下一张同时展开成完整卡、算看过")
}
w4("换完", 2) { cards4["帮我查下周三的航班"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.5) {
    let c = cards4["把这页翻译成英文"]!, d = cards4["帮我查下周三的航班"]!
    check(!c.impl.window.isVisible && item4(c)?.kind == .dot, "翻译那张：窗口收起、成了圆点")
    // ⑥ 展开后 1 分钟没理 → 收回胶囊（看过的不琥珀）
    ff(55)
    check(d.impl.pill.countdownShown > 0, "右上角展开着、快到 1 分钟：倒计时细线")
    ff(6)
    check(d.impl.dock == .shelf && !shelf.isAmber(d.impl), "展开后 1 分钟没理：收回胶囊（看过了，不闪）")
}
w4("航班收回胶囊", 3) { cards4["帮我查下周三的航班"].map { !$0.impl.animBusy && !$0.impl.window.isVisible } ?? false }
g4(0.2) {
    let d = cards4["帮我查下周三的航班"]!
    check(item4(d)?.ring.ring == AgentStatusRing.Ring.none && item4(d)?.status.ind == "✓", "做完看过：绿勾（\(item4(d)?.status.ind ?? "-")）")
    // ⑦ 精简卡 1 分钟没理 → 收回胶囊、琥珀闪，直到你点它
    _ = open4("Q4 预算超了吗", app: "com.apple.iWork.Numbers", window: FAKE_WIN)
}
g4(0.4) {
    outside4()
    let e = cards4["Q4 预算超了吗"]!
    check(e.impl.dock == .shelf, "预算那个：点别处收到右上角")
}
w4("预算胶囊落地", 3) { cards4["Q4 预算超了吗"].map { !$0.impl.animBusy && !$0.impl.window.isVisible } ?? false }
g4(0.2) {
    let e = cards4["Q4 预算超了吗"]!
    e.setMessage("超了 3 项，研发的官网改版超得最多。")
    e.setRunning(false)
    check(e.impl.dock == .expanded && e.impl.compact, "做完：精简卡展开")
}
w4("预算精简卡长出来", 3) { cards4["Q4 预算超了吗"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.3) {
    let e = cards4["Q4 预算超了吗"]!
    ff(61)
    check(e.impl.dock == .shelf && shelf.isAmber(e.impl), "精简卡 1 分钟没理：收回胶囊，琥珀")
}
w4("预算琥珀胶囊落地", 3) { cards4["Q4 预算超了吗"].map { !$0.impl.animBusy && (item4($0)?.alphaValue ?? 0) > 0.9 } ?? false }
g4(0.3) {
    let e = cards4["Q4 预算超了吗"]!
    rest4 = rects4(e)
    hoverEnter4(item4(e))
}
g4(0.4) {
    let e = cards4["Q4 预算超了吗"]!
    check(shelf.strip(for: e.impl)?.peekedItem == nil && rects4(e) == rest4 && rest4.first?.width == 248, "指针停在带字的胶囊上：不变（\(rest4.map(\.width))）")
    hoverExit4(item4(e), to: nil)
}
g4(0.3) {
    let e = cards4["Q4 预算超了吗"]!
    let it = item4(e)
    check(it?.kind == .capsule && it?.ring.ring == .amber && it?.ring.amberBreathing == true, "琥珀的排最前、是胶囊，一呼一吸地闪")
    check(it?.status.line == "完成了 · 点开看" && it?.status.ind == "●", "胶囊写「完成了 · 点开看」●")
    snapshotShelf("4a_amber_capsule")
    AgentShellStyle.reduceMotionOverride = true
    shelf.refreshItems(force: true)
    check(it?.ring.amberBreathing == false && it?.ring.amberShown == true, "减弱动态效果：琥珀常亮、不闪")
    check(it?.ring.rainbowSpinning == false, "减弱动态效果：彩虹不转")
    AgentShellStyle.reduceMotionOverride = nil
    shelf.refreshItems(force: true)
    check(item4(cards4["整理这周的邮件"])?.ring.rainbowSpinning == true, "恢复：在跑的彩虹环又转起来")
    // 点它：展开完整卡，原窗口亮一下
    let n0 = shelf.pingLog.count
    click4(it)
    check(e.impl.dock == .expanded && !e.impl.compact && e.impl.seen && !shelf.isAmber(e.impl), "点琥珀的胶囊：展开完整卡、算看过、不再闪")
    check(shelf.pingLog.count == n0 + 1 && shelf.pingLog.last == FAKE_FRAME, "点了：发起时那个窗口亮一下边框")
}
w4("预算完整卡展开", 3) { cards4["Q4 预算超了吗"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.2) {
    ff(61)
    let e = cards4["Q4 预算超了吗"]!
    check(e.impl.dock == .shelf && !shelf.isAmber(e.impl), "1 分钟没碰：收回（看过的不闪）")
    // ⑧ 钉住的手边卡：1 分钟、点别处都不收；取消钉住后关闭钮是「–」
    let f = open4("一直盯着这个构建", at: CGPoint(x: vis.minX + 360, y: vis.minY + 300))
    f.setPinned(true)
}
w4("预算收回去", 3) { cards4["Q4 预算超了吗"].map { !$0.impl.animBusy } ?? false }
g4(0.4) {
    let f = cards4["一直盯着这个构建"]!
    ff(61)
    outside4()
    check(f.impl.dock == .float && f.impl.window.isVisible, "钉住的：1 分钟没碰、点别处都不收")
    f.setPinned(false)
    check(press("收到右上角", in: f.impl.window), "在跑、没钉住：按「–」")
    check(f.impl.dock == .shelf, "「–」= 收到右上角（任务照跑）")
}
w4("构建胶囊落地", 3) { cards4["一直盯着这个构建"].map { !$0.impl.animBusy && !$0.impl.window.isVisible } ?? false }
// ⑨ 胶囊拖出来 → 松手的地方一张独立的卡（钉住）；拖顶栏回右上角 → 收回胶囊、取消钉住；往右划 → 停止并移除
var drop4 = CGPoint.zero
var pillStart4 = CGPoint.zero
g4(0.2) {
    let b = cards4["整理这周的邮件"]!
    guard let it = item4(b) else { check(false, "邮件那个在右上角"); return }
    let p0 = mid4(it.screenRectCG)
    check(panel.cardHit(at: p0) == true, "胶囊算「顶部」：全屏层一指滑动交给它拖")
    check(panel.touchDragBegan(at: p0), "全屏层转来的拖动从胶囊开始")
    panel.touchDragMoved(to: CGPoint(x: p0.x - 40, y: p0.y + 120))
    drop4 = CGPoint(x: vis.minX + 420, y: vis.minY + 360)
    panel.touchDragMoved(to: drop4)
    check(shelf.zone?.isShown == true && shelf.zone?.isHot == false, "拖着：右上角出现虚线框（没进去）")
    check(it.lifted, "原位只留一个淡影")
}
g4(0.1) {
    panel.touchDragEnded()
    let b = cards4["整理这周的邮件"]!
    check(b.impl.dock == .float && b.impl.isPinned, "往外拖松手：一张独立的卡，自动钉住")
}
w4("拖出来的卡长出来", 3) { cards4["整理这周的邮件"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.3) {
    let b = cards4["整理这周的邮件"]!
    geomCheck(abs(b.impl.columnFrameCG.minX - (drop4.x - 40)) < 2 && abs(b.impl.columnFrameCG.minY - (drop4.y - 22)) < 2, "就在松手的地方（\(b.impl.columnFrameCG.origin)）")
    check(item4(b) == nil, "胶囊架上没有它了")
    ff(61)
    check(b.impl.dock == .float, "拖出来的（钉住）：1 分钟也不收")
    // 拖顶栏回右上角
    let pc = mid4(b.impl.pillRectCG)
    pillStart4 = pc
    check(panel.touchDragBegan(at: pc), "全屏层转来的拖动从问题胶囊开始")
    panel.touchDragMoved(to: CGPoint(x: pc.x + 200, y: pc.y - 100))
    check(shelf.zone?.isShown == true && shelf.zone?.isHot == false && shelf.zone?.text == "拖到这里 = 收回右上角", "拖顶栏：虚线框「拖到这里 = 收回右上角」")
    panel.touchDragMoved(to: CGPoint(x: vis.maxX - 120, y: vis.minY + 30))
    check(shelf.zone?.isHot == true && shelf.zone?.text == "松手 → 收回右上角", "拖进去：虚线框亮蓝「松手 → 收回右上角」")
    if let z = shelf.zone, let zv = z.window.contentView {
        // 卡片跟着手指挪到了虚线框里（问题胶囊在手指下面）
        let target = CGPoint(x: vis.maxX - 120, y: vis.minY + 30)
        let d = CGPoint(x: target.x - pillStart4.x, y: target.y - pillStart4.y)
        let strips: [(NSView, CGRect)] = shelf.allStrips.compactMap { s in s.window.contentView.map { ($0, s.frameCG) } }
        let moved = b.impl.columnFrameCG.offsetBy(dx: d.x, dy: d.y)
        snapshotParts(strips + [(zv, z.frameCG)] + shellParts(b.impl, offset: d), "4a_drop_frame",
                      crop: z.rectCG.union(moved).insetBy(dx: -24, dy: -14))
    }
    panel.touchDragEnded()
    check(b.impl.dock == .shelf && !b.impl.isPinned, "松手：收回胶囊，取消钉住")
}
w4("邮件胶囊落地", 3) { cards4["整理这周的邮件"].map { !$0.impl.animBusy && !$0.impl.window.isVisible && (item4($0)?.alphaValue ?? 0) > 0.9 } ?? false }
g4(0.2) {
    let b = cards4["整理这周的邮件"]!
    check(shelf.zone?.isShown == false, "虚线框收起")
    check(order4(b).firstIndex(of: "整理这周的邮件") != nil, "按状态排回去（\(order4(b))）")
    // 往右快速一划：在跑的停止并移除
    guard let it = item4(b) else { return }
    let p = mid4(it.screenRectCG)
    _ = panel.touchDragBegan(at: p)
    panel.touchDragMoved(to: CGPoint(x: p.x + 40, y: p.y + 2))
    panel.touchDragMoved(to: CGPoint(x: p.x + 110, y: p.y + 4))
    check(it.swipeOffset > 100 && it.alphaValue < 0.5, "往右划：跟着手指走、越来越淡")
    panel.touchDragEnded()
}
g4(0.5) {
    let b = cards4["整理这周的邮件"]!
    check(b.impl.isClosing && stops4.contains("整理这周的邮件"), "往右划走：在跑的先停止，再移除")
    // 做完的划走（这次用鼠标）：只移除
    let d = cards4["帮我查下周三的航班"]!
    guard let it = item4(d), let w = it.window else { check(false, "航班那个在右上角"); return }
    let p0 = center(it)
    for (t, dx) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 50), (.leftMouseDragged, 120), (.leftMouseUp, 120)] as [(NSEvent.EventType, CGFloat)] {
        if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: p0.x + dx, y: p0.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { w.sendEvent(e) }
    }
}
w4("划走的航班那个关掉", 2) { shelf.recent.first?.topic == "帮我查下周三的航班" }
g4(0.1) {
    let d = cards4["帮我查下周三的航班"]!
    check(d.impl.isClosing && !stops4.contains("帮我查下周三的航班"), "做完的划走：只移除，不用停")
    check(shelf.recent.prefix(2).map(\.topic) == ["帮我查下周三的航班", "整理这周的邮件"], "划走的都进「最近」（\(shelf.recent.map(\.topic))）")
    // ⑩ 6 个对话：1 个胶囊 + 4 个圆点 +「+1」
    for (i, q) in ["对比三家酒店", "写纪要", "查 Leo 的空闲时间"].enumerated() {
        later(Double(i) * 0.4) {
            _ = open4(q, at: CGPoint(x: vis.minX + 300 + CGFloat(i) * 30, y: vis.minY + 260 + CGFloat(i) * 20))
            later(0.35) { outside4() }
        }
    }
}
w4("6 个都在右上角", 6) { shelf.shelved.count == 6 && shelf.shelved.allSatisfy { !$0.animBusy } }
g4(0.4) {
    let x = cards4["写纪要"]!
    check(order4(x) == ["查 Leo 的空闲时间", "写纪要", "对比三家酒店", "一直盯着这个构建", "Q4 预算超了吗", "+1"]
          && kinds4(x) == [.dot, .dot, .dot, .dot, .dot, .more], "6 个（没有等你的）：打头的 + 4 个圆点 +「+1」；在跑的新的在前，做完看过的在后（\(order4(x))）")
    check(item4(cards4["Q4 预算超了吗"])?.showsCheck == true, "做完看过的圆点：右下角绿勾")
    snapshotShelf("4a_capsule_dots_more")
    // 点「+1」：任务面板
    click4(shelf.strip(for: x.impl)?.moreItem)
}
g4(0.4) {
    guard let p = shelf.taskPanel else { check(false, "任务面板"); return }
    check(p.isOpen && p.rows.active.count == 6, "点「+1」：任务面板列出 6 个（\(p.rows.active.count)）")
    check(p.rows.recent.map(\.title).prefix(3) == ["帮我查下周三的航班", "整理这周的邮件", "今天天气怎么样"], "下面「最近」关掉的（\(p.rows.recent.map(\.title))）")
    snapshotShelf("4a_task_panel", panelToo: true)
    check(press("停止：对比三家酒店", in: p.window) && stops4.contains("对比三家酒店"), "面板里按 ■：停止这一个")
}
g4(0.4) {
    guard let p = shelf.taskPanel else { return }
    check(hasButton("关闭：对比三家酒店", in: p.window), "停下以后那一行变成 ×（关闭）")
    check(press("关闭：Q4 预算超了吗", in: p.window), "面板里按 ×：关闭一个")
}
g4(0.4) {
    check(cards4["Q4 预算超了吗"]!.impl.isClosing && shelf.recent.first?.topic == "Q4 预算超了吗", "关掉的进「最近」")
    if let p = shelf.taskPanel { check(press("关闭：把这页翻译成英文", in: p.window), "再关一个（后面少几个圆点好看清）") }
    outside4()
    check(shelf.taskPanel?.isOpen == false, "点别处：任务面板收起")
    // 长按任意胶囊（全屏层转来的长按）：任务面板
    let x = cards4["写纪要"]!
    if let it = item4(cards4["查 Leo 的空闲时间"]) { check(panel.touchHoldBegan(at: mid4(it.screenRectCG)), "全屏层长按胶囊：接住") }
    panel.touchHoldEnded(at: .zero)
    check(shelf.taskPanel?.isOpen == true && x.impl.dock == .shelf, "长按胶囊：任务面板（不展开）")
    outside4()
}
g4(0.4) {
    // 鼠标按住圆点 0.6 秒：任务面板
    guard let it = item4(cards4["写纪要"]), let w = it.window else { return }
    let pt = center(it)
    if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
    later(0.65) {
        if let e = NSEvent.mouseEvent(with: .leftMouseUp, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) { w.sendEvent(e) }
    }
}
g4(0.8) {
    check(shelf.taskPanel?.isOpen == true && cards4["写纪要"]!.impl.dock == .shelf, "鼠标按住圆点：任务面板（松手不展开）")
    outside4()
    // ⑪ 顺序：琥珀的最前（先到先排）→ 在跑的（新的在前）→ 做完看过的
    let x = cards4["查 Leo 的空闲时间"]!
    click4(item4(x))
}
w4("Leo 那个展开", 3) { cards4["查 Leo 的空闲时间"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.2) {
    let x = cards4["查 Leo 的空闲时间"]!
    check(press("钉住", in: x.impl.window), "钉住展开着的这张")
    cards4["写纪要"]!.askPermission(title: "允许写入文件？", detail: "~/Desktop/纪要.md", options: [(id: "allow_once", name: "允许", kind: "allow_once"), (id: "reject_once", name: "拒绝", kind: "reject_once")]) { _ in }
}
g4(0.2) {
    let f = cards4["一直盯着这个构建"]!
    f.setMessage("构建过了，用了 4 分钟。")
    f.setRunning(false)
    _ = open4("新开的一个", at: CGPoint(x: vis.minX + 380, y: vis.minY + 320))
}
g4(0.3) {
    ff(61)
}
w4("新开的那个收到右上角", 3) { cards4["新开的一个"].map { $0.impl.dock == .shelf && !$0.impl.animBusy } ?? false }
g4(0.3) {
    let x = cards4["查 Leo 的空闲时间"]!
    check(order4(cards4["写纪要"]!) == ["写纪要", "一直盯着这个构建", "新开的一个", "对比三家酒店"] && kinds4(cards4["写纪要"]!).allSatisfy { $0 == .dot },
          "顺序：等你确认的（先到）→ 做完没看的 → 在跑的 → 做完看过的；有一张展开着时都是圆点（\(order4(cards4["写纪要"]!))）")
    check(x.impl.nextWaiting?.topic == "写纪要" && x.impl.nextWaiting?.count == 2, "「下一个等你的：写纪要 · 共 2 个」")
    check(item4(cards4["写纪要"])?.status.line == "等你确认：允许写入文件？", "等你确认的圆点：提示里写等你确认")
    // ⑫ 变淡 / 归档：先准备一个做完看过的（开新对话时手边那张有内容的收到右上角、空的关掉）
    x.setPinned(false)
    x.impl.close(animated: false)     // Leo 那个用完了（直接关掉，不测这条路）
    let h1 = open4("这段代码什么意思", at: CGPoint(x: vis.minX + 300, y: vis.minY + 500))
    h1.setMessage("它在启动时注册了一个定时器。")
    h1.setRunning(false)
}
g4(0.3) {
    let h1 = cards4["这段代码什么意思"]!
    mouseClick(h1.impl.window, at: center(h1.impl.conclusion))      // 看过
    let h2 = open4("空的一个", at: CGPoint(x: vis.minX + 320, y: vis.minY + 520), running: false)
    check(h1.impl.dock == .shelf, "开新对话：手边那张有内容的收到右上角")
    _ = h2
}
g4(0.3) {
    let h3 = open4("再看一段", at: CGPoint(x: vis.minX + 340, y: vis.minY + 540), running: false)
    check(cards4["空的一个"]!.impl.isClosing, "开新对话：手边那张什么都没有的关掉")
    check(press("关闭", in: h3.impl.window), "关掉这个空的")
}
w4("都收好", 4) { shelf.convs.filter { $0.dock == .shelf }.allSatisfy { !$0.animBusy } && shelf.expanded == nil }
g4(0.3) {
    let main = cards4["对比三家酒店"]!
    main.isMain = true
    check(order4(main) == ["写纪要", "一直盯着这个构建", "新开的一个", "这段代码什么意思", "对比三家酒店"], "5 个：都看得见（\(order4(main))）")
    check(item4(main)?.showsMain == true, "主会话：圆点上一个小「主」")
    ff(601)
    let h1 = cards4["这段代码什么意思"]!, f = cards4["一直盯着这个构建"]!
    check(h1.impl.stale && item4(h1)?.ring.dashed == true && (item4(h1)?.alphaValue ?? 1) < 0.6, "10 分钟没碰、都看过了：变淡 + 虚线")
    check(!main.impl.stale, "主会话不变淡")
    check(!f.impl.stale && f.impl.hasUnseen, "有没看过的不变淡")
    check(!cards4["新开的一个"]!.impl.stale, "在跑的不变淡")
    check(!cards4["写纪要"]!.impl.stale, "等你确认的（没看过）不变淡")
    snapshotShelf("4a_faded_capsule")
}
g4(0.3) {
    // 碰一下就恢复（点它 = 展开，过 1 分钟收回，之后从头算）
    let h1 = cards4["这段代码什么意思"]!
    click4(item4(h1))
    check(!h1.impl.stale && h1.impl.dock == .expanded, "点变淡的：恢复、展开")
}
w4("代码那个展开", 3) { cards4["这段代码什么意思"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.2) { ff(61) }
w4("代码那个收回", 3) { cards4["这段代码什么意思"].map { $0.impl.dock == .shelf && !$0.impl.animBusy } ?? false }
g4(0.3) {
    let n0 = shelf.noticeLog.count
    ff(1200)
    let h1 = cards4["这段代码什么意思"]!
    check(h1.impl.dock == .shelf && h1.impl.stale, "碰过的从头算：又变淡了，但还没到归档")
    check(cards4["对比三家酒店"]!.impl.dock == .shelf, "主会话不归档")
    check(cards4["写纪要"]!.impl.dock == .shelf, "等你拍板 / 确认的不归档")
    check(cards4["一直盯着这个构建"]!.impl.dock == .shelf, "没看过的不归档")
    check(cards4["新开的一个"]!.impl.dock == .shelf, "在跑的不归档")
    check(shelf.noticeLog.count == n0, "还没有归档的")
    ff(620)
    check(h1.impl.dock == .archived && !h1.impl.window.isVisible && item4(h1) == nil, "30 分钟没碰、都看过了：归档（胶囊架上拿掉）")
    check(shelf.noticeLog.count == n0 + 1 && shelf.noticeLog.last == "归档了 1 个 30 分钟没碰的对话 · 任务面板里能找回", "提示一句（\(shelf.noticeLog.last ?? "-")）")
    // 锚换给另一个：原来的主会话已经 30 多分钟没碰，但锁着的时候不算，从换下来这一刻重新算（不能下一拍就变淡、归档）
    let oldMain = cards4["对比三家酒店"]!, newMain = cards4["写纪要"]!
    shelf.setMain(newMain.impl, true)
    ff(1)
    check(!oldMain.isMain && newMain.isMain, "锚换给另一个：同时只有一个")
    check(oldMain.impl.dock == .shelf && !oldMain.impl.stale, "换下来的主会话：不马上变淡、归档（从解除时重新算）")
    shelf.setMain(oldMain.impl, true)
}
g4(0.3) {
    // 几个一起归档：只提示一次
    let a1 = open4("一起归档 1", at: CGPoint(x: vis.minX + 300, y: vis.minY + 300))
    a1.setMessage("好。")
    a1.setRunning(false)
    mouseClick(a1.impl.window, at: center(a1.impl.conclusion))
    let a2 = open4("一起归档 2", at: CGPoint(x: vis.minX + 320, y: vis.minY + 320))
    a2.setMessage("行。")
    a2.setRunning(false)
    mouseClick(a2.impl.window, at: center(a2.impl.conclusion))
    let a3 = open4("一起归档 3", at: CGPoint(x: vis.minX + 340, y: vis.minY + 340), running: false)
    _ = a3
}
w4("两个收好", 3) { shelf.convs.filter { $0.topic.hasPrefix("一起归档") && $0.dock == .shelf }.count == 2 && shelf.convs.allSatisfy { !$0.animBusy } }
g4(0.2) {
    _ = press("关闭", in: cards4["一起归档 3"]!.impl.window)
    let n0 = shelf.noticeLog.count
    ff(1801)
    let a1 = cards4["一起归档 1"]!, a2 = cards4["一起归档 2"]!
    check(a1.impl.dock == .archived && a2.impl.dock == .archived, "两个同时到点：一起归档")
    check(shelf.noticeLog.count == n0 + 1 && shelf.noticeLog.last == "归档了 2 个 30 分钟没碰的对话 · 任务面板里能找回",
          "几个一起归档只提示一次（\(shelf.noticeLog.last ?? "-")）")
    // ⑬ 设置 0 = 从不
    setPrefs4(fade: 0, archive: 0)
    let a0 = shelf.archived.count
    ff(60 * 600)
    check(shelf.shelved.allSatisfy { !$0.stale } && shelf.archived.count == a0, "设置成「从不」：不变淡、不归档")
    setPrefs4(fade: 10, archive: 30)
    // 任务面板：已归档的点一下放回；「最近」的点一下重新打开
    shelf.openPanel(from: item4(cards4["写纪要"]))
}
g4(0.4) {
    guard let p = shelf.taskPanel else { return }
    check(p.rows.archived.map(\.title).sorted() == ["一起归档 1", "一起归档 2", "这段代码什么意思"], "面板「已归档」（\(p.rows.archived.map(\.title))）")
    check(press("放回：这段代码什么意思", in: p.window), "点已归档的一行")
    let h1 = cards4["这段代码什么意思"]!
    check(h1.impl.dock == .expanded && !h1.impl.compact && p.isOpen == false, "放回右上角并展开")
}
w4("放回的那张展开", 3) { shelf.convs.allSatisfy { !$0.animBusy } }
g4(0.3) {
    // ⑭ 点别处：右上角展开的完整卡收回胶囊（什么都办完了也不关掉；只有屏幕中间、没钉住的才会点别处就没了）
    let h1 = cards4["这段代码什么意思"]!
    outside4()
    check(h1.impl.dock == .shelf && !h1.impl.isClosing, "右上角展开的完整卡、什么都办完了：点别处收回胶囊，不关掉")
    h1.impl.close(animated: true)       // 关掉 → 进「最近」（下面看「最近」）
    shelf.openPanel(from: item4(cards4["写纪要"]))
}
g4(0.4) {
    guard let p = shelf.taskPanel, let t = shelf.recent.last?.topic else { check(false, "「最近」里有关掉的"); return }
    check(shelf.recent.count == 5, "「最近」最多 5 个（\(shelf.recent.map(\.topic))）")
    check(press("重新打开：" + t, in: p.window) && reopened4 == [t], "「最近」里点一下：重新打开（交给调用方接着聊）")
    check(!shelf.recent.contains { $0.topic == t }, "重新打开的从「最近」拿掉")
}
g4(0.3) {
    outside4()
    let m1 = open4("周会改到哪天", at: CGPoint(x: vis.minX + 300, y: vis.minY + 300))
    m1.setMessage("挑一个时间。" + block(#"{"id":"pick","type":"choice","title":"周会改到","options":[{"label":"周二 10:00","actions":[{"label":"就这个","do":"agent","primary":true}]},{"label":"周四 15:00","actions":[{"label":"就这个","do":"agent","primary":true}]}]}"#))
    m1.setRunning(false)
}
g4(0.4) {
    let m1 = cards4["周会改到哪天"]!
    check(m1.impl.undecidedCount == 1 && m1.impl.hasOutstanding, "有没拍的板：算没办完")
    outside4()
    check(m1.impl.dock == .shelf && shelf.isAmber(m1.impl), "有没拍的板：点别处收到右上角（琥珀），不关")
    let m2 = open4("帮我删掉旧日志", at: CGPoint(x: vis.minX + 320, y: vis.minY + 320))
    m2.askPermission(title: "允许执行命令？", detail: "rm ~/logs/*.old", options: [(id: "allow_once", name: "允许一次", kind: "allow_once"), (id: "reject_once", name: "拒绝", kind: "reject_once")]) { _ in }
}
g4(0.4) {
    outside4()
    let m2 = cards4["帮我删掉旧日志"]!
    check(m2.impl.dock == .shelf && shelf.isAmber(m2.impl), "等你确认权限：点别处收到右上角（琥珀）")
    let m3 = open4("回复 Hanne", at: CGPoint(x: vis.minX + 340, y: vis.minY + 340))
    m3.setMessage("写好了。" + block(#"{"id":"rep","type":"object","title":"给 Hanne 的回复","rows":[{"title":"周三见"}],"actions":[{"label":"发送","do":"agent"}]}"#))
    m3.setRunning(false)
}
g4(0.4) {
    let m3 = cards4["回复 Hanne"]!
    check(pressOn("rep", "发送", m3.impl) && actions4.count == 1, "点开那张，按了交回 Agent 的按钮")
    check(m3.impl.isWorking && m3.impl.hasOutstanding, "交回 Agent 的还没回报：算在干活")
    outside4()
    check(m3.impl.dock == .shelf, "交回的还在办：点别处收到右上角（不丢）")
    let n1 = open4("主会话", at: CGPoint(x: vis.minX + 360, y: vis.minY + 360))
    n1.setMessage("好的。")
    n1.setRunning(false)
    n1.isMain = true
}
g4(0.4) {
    let n1 = cards4["主会话"]!
    check(n1.impl.closeBlock.button.accessibilityLabel() == "关闭", "主会话：关闭钮照常是「关闭」（关掉 = 解除，4b 照稿里的 ✕；点别处才只收不关）")
    outside4()
    check(n1.impl.dock == .shelf && !n1.impl.isClosing, "主会话：做完了点别处也只收到右上角，不关")
    // 原窗口不知道在哪：点了不亮，也不出错
    let n0 = shelf.pingLog.count
    let first = shelf.strip(for: n1.impl)?.shownItems.first
    let fc = first?.conv
    click4(first)
    check(fc != nil && fc?.originWindow == nil && shelf.pingLog.count == n0 && fc?.dock == .expanded, "原窗口位置拿不到：照样展开，不亮边框")
}
w4("最后一张展开", 3) { shelf.convs.allSatisfy { !$0.animBusy } }
g4(0.3) {
    // 钉住的手边卡：多久都不归档、不变淡（只有收在右上角的才算）
    let pn = open4("钉在桌上的", at: CGPoint(x: vis.minX + 400, y: vis.minY + 420))
    pn.setMessage("好。")
    pn.setRunning(false)
    pn.setPinned(true)
    ff(4000)
    check(pn.impl.dock == .float && pn.impl.window.isVisible && !pn.impl.stale, "钉住的：过了很久也不变淡、不归档")
}
// ⑯ 点开看过的：收起来以后没拍的板不再闪琥珀（还写「还有 1 件要你拍板」、还算没办完）；之后新到的决策卡照样闪
let TEAM4 = #"{"id":"team","type":"choice","title":"团建去哪","options":[{"label":"爬山","actions":[{"label":"就这个","do":"agent","primary":true}]},{"label":"桌游","actions":[{"label":"就这个","do":"agent","primary":true}]}]}"#
let TIME4 = #"{"id":"when","type":"choice","title":"几点出发","options":[{"label":"9 点","actions":[{"label":"就这个","do":"agent","primary":true}]},{"label":"10 点","actions":[{"label":"就这个","do":"agent","primary":true}]}]}"#
g4(0.3) {
    let k = open4("这周五团建去哪", at: CGPoint(x: vis.minX + 420, y: vis.minY + 440))
    k.setMessage("挑一个。" + block(TEAM4))
    k.setRunning(false)
}
g4(0.4) {
    let k = cards4["这周五团建去哪"]!
    outside4()
    check(k.impl.dock == .shelf && shelf.isAmber(k.impl), "没点开过、没拍的板：收到右上角，琥珀")
}
w4("团建收到右上角", 3) { cards4["这周五团建去哪"].map { !$0.impl.animBusy } ?? false }
g4(0.3) { shelf.expand(cards4["这周五团建去哪"]!.impl, auto: false) }
w4("团建展开", 3) { cards4["这周五团建去哪"].map { $0.impl.dock == .expanded && !$0.impl.animBusy } ?? false }
g4(0.3) {
    let k = cards4["这周五团建去哪"]!
    shelf.shelve(k.impl, unpin: false, animated: false)
    let st = k.impl.shelfStatus()
    check(k.impl.dock == .shelf && !shelf.isAmber(k.impl) && item4(k)?.ring.ring != .amber, "点开看过再收起来：不再闪琥珀")
    check(k.impl.undecidedCount == 1 && k.impl.hasOutstanding, "还算没拍板、没办完（点别处不关、不归档）")
    check(st.line == "还有 1 件要你拍板" && st.tone == .plain, "胶囊上照写「还有 1 件要你拍板」，不是琥珀（\(st.line) · \(st.tone)）")
    check(k.impl.cardStateRecords().values.contains { $0.acked == true }, "看过记进对话记录（重新打开、重启放回后不再闪）")
    // 后台的事有结果了、Agent 自己接着做，报了一张新的决策卡：新的照样闪（看过的那张不算）
    k.beginAgentRound("后台的事有结果了")
    k.setMessage("再定个时间。" + block(TIME4))
    k.setRunning(false)
    shelf.tick()
    check(k.impl.undecidedCount == 2 && k.impl.needsYou && k.impl.shelfStatus().tone == .amber, "新到一张没看过的决策卡：又算等你（\(k.impl.undecidedCount) 件）")
    check(k.impl.dock == .expanded && k.impl.compact, "没别的展开着：自己展开精简卡找你")
}
w4("团建精简卡长出来", 3) { cards4["这周五团建去哪"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.2) {
    // 没理它就收回去：照样闪琥珀（自己展开的不算看过）
    let k = cards4["这周五团建去哪"]!
    shelf.shelve(k.impl, unpin: false, animated: false)
    // 圆点满了，它收在「+N」里：那一格跟着琥珀
    check(shelf.isAmber(k.impl) && item4(k) == nil && shelf.strip(for: k.impl)?.entries.first { $0.kind == .more }?.amber == true, "没理它收回去：又闪琥珀（\(order4(k))）")
}
// ⑰ 重启后放回上次开着的：直接收在胶囊架上（不展开、不飞、窗口不出来），放好之前不找你；放好后照上次看没看过（不自己展开）；归档的还在归档里
g4(0.3) {
    let r1 = panel.openAgentCard(question: "放回来的对话", near: .zero, agentName: "x", appBundleID: "com.apple.mail", restoring: (archived: false, main: false))
    cards4["放回来的对话"] = r1
    r1.setMessage("挑一个。" + block(TEAM4))
    r1.setRunning(false)
    shelf.tick()
    check(r1.impl.dock == .shelf && r1.impl.restoring && !r1.impl.window.isVisible && !shelf.isAmber(r1.impl) && shelf.expanded?.restoring != true,
          "放回：收在胶囊架上，窗口没出来，放好之前不找你、不闪")
    let r2 = panel.openAgentCard(question: "放回来的归档", near: .zero, agentName: "x", restoring: (archived: true, main: false))
    cards4["放回来的归档"] = r2
    r2.setMessage("好。")
    r2.setRunning(false)
    r2.finishRestore(seen: true)
    check(r2.impl.dock == .archived && item4(r2) == nil && !r2.impl.window.isVisible, "放回归档的：还在归档里（胶囊架上没有）")
    let ex0 = shelf.expanded
    r1.finishRestore(seen: true)
    shelf.tick()
    check(!r1.impl.restoring && r1.impl.dock == .shelf && shelf.expanded === ex0 && shelf.isAmber(r1.impl),
          "放好了：上次就没拍的板照样闪琥珀，但不自己展开")
}
// ⑱ 长任务收走：在用工具、5 秒没出新的回答 → 收到右上角（不等 1 分钟、不出倒计时线）；出了回答从头算；
//   只在想 / 在答的（快速回复）、等你确认权限的不收。前两次从手边收走时胶囊架下面提示一句，第三次起不提示。
//   顶上「–」「✕」意思固定：还在跑时点 ✕ 先变宽写「停下并关闭」，再点一下才关
g4(0.3) {
    AgentShelf.shelveHintKey = "answerDemoShelveHint"
    UserDefaults.standard.removeObject(forKey: "answerDemoShelveHint")
    let q = open4("跑一遍单元测试", at: CGPoint(x: vis.minX + 440, y: vis.minY + 460))
    q.upsertTool(id: "u1", title: "运行 npm test", kind: .execute, status: "in_progress", detail: nil)
    ff(4)
    check(q.impl.dock == .float && q.impl.executingQuietly && q.impl.countdown == nil, "在用工具、4 秒：还在手边，不出倒计时线")
    q.setMessage("跑到第 3 个包了。")
    check(!q.impl.executingQuietly, "出了一句回答：在答的不算干活")
    q.upsertTool(id: "u2", title: "运行 npm test -w core", kind: .execute, status: "in_progress", detail: nil)
    ff(4)
    check(q.impl.dock == .float, "答完一句接着用工具、4 秒：还在手边（从那句回答算起）")
    let n0 = shelf.noticeLog.count
    ff(1.5)
    check(q.impl.dock == .shelf, "在用工具、5 秒没出新的回答：长任务，收到右上角")
    check(shelf.noticeLog.count == n0 + 1 && shelf.noticeLog.last == AgentShelf.shelveHintText, "头一次从手边收走：提示一句怎么用（\(shelf.noticeLog.last ?? "-")）")
}
w4("单元测试收到右上角", 3) { cards4["跑一遍单元测试"].map { !$0.impl.animBusy } ?? false }
g4(0.3) {
    // 只在想、没用工具：快速回复，5 秒不收
    let t = open4("这句话怎么翻译", at: CGPoint(x: vis.minX + 460, y: vis.minY + 480))
    ff(6)
    check(t.impl.dock == .float && !t.impl.executingQuietly, "只在想、没用工具：5 秒不收，等它答完")
    // 用了工具、在等你确认权限：你正被问着，不收
    t.upsertTool(id: "w1", title: "写文件：译文.txt", kind: .edit, status: "pending", detail: nil)
    t.askPermission(title: "允许写文件？", detail: "译文.txt", options: [(id: "allow_once", name: "允许一次", kind: "allow_once"), (id: "reject_once", name: "拒绝", kind: "reject_once")]) { _ in }
    ff(6)
    check(t.impl.dock == .float && !t.impl.executingQuietly, "在等你确认权限：不收走")
    check(!t.impl.minBlock.isHidden && hasButton("收到右上角", in: t.impl.window) && hasButton("关闭", in: t.impl.window), "顶上「–」收到右上角、「✕」关闭都在")
    check(press("关闭", in: t.impl.window) && !t.impl.isClosing && hasButton("停下并关闭", in: t.impl.window), "还在跑：点 ✕ 先变「停下并关闭」，没关")
}
w4("关闭钮变宽写字", 2) { cards4["这句话怎么翻译"].map { $0.impl.closeBlock.frame.width > 60 } ?? false }
g4(0.2) {
    let t = cards4["这句话怎么翻译"]!
    check(t.impl.pill.frame.maxX < t.impl.minBlock.frame.minX && t.impl.closeBlock.frame.maxX - t.impl.pill.frame.minX <= AgentShellMetrics.column + 0.5,
          "「停下并关闭」变宽：问题胶囊让出来，右边还和中间一列齐")
    check(press("停下并关闭", in: t.impl.window) && t.impl.isClosing, "再点一下：停下并关闭")
    // 第二次从手边收走也提示，第三次起不提示
    let h2 = open4("第二个长任务", at: CGPoint(x: vis.minX + 480, y: vis.minY + 500))
    let n0 = shelf.noticeLog.count
    shelf.shelve(h2.impl, unpin: false)
    check(shelf.noticeLog.count == n0 + 1 && shelf.noticeLog.last == AgentShelf.shelveHintText, "第二次从手边收走：也提示")
}
w4("第二个收到右上角", 3) { cards4["第二个长任务"].map { !$0.impl.animBusy } ?? false }
g4(0.3) {
    let h3 = open4("第三个长任务", at: CGPoint(x: vis.minX + 500, y: vis.minY + 520))
    let n0 = shelf.noticeLog.count
    shelf.shelve(h3.impl, unpin: false)
    check(shelf.noticeLog.count == n0, "第三次起不再提示")
    AgentShelf.shelveHintKey = nil
}
w4("第三个收到右上角", 3) { cards4["第三个长任务"].map { !$0.impl.animBusy } ?? false }
g4(0.3) {
    // 收尾：全部关掉
    for c in shelf.convs { c.close(animated: false) }
    shelf.closePanel()
}
g4(0.5) {
    check(shelf.convs.isEmpty && !panel.hasVisibleCard, "4a：都关掉了")
    check(shelf.allStrips.allSatisfy { $0.shownItems.isEmpty && !$0.window.isVisible }, "胶囊架收起")
    AgentShelf.now = { CACurrentMediaTime() }
}
// ⑮ 做完看过的只留图标；指针停上去展开成带字的胶囊（跟踪区转来的进出：直接调圆点的 mouseEntered / mouseExited，指针在哪由 pointer4 给）
func hoverEnter4(_ it: AgentShelfItem?) {
    guard let it else { return }
    pointer4 = mid4(it.screenRectCG)
    if let e = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: it.window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) { it.mouseEntered(with: e) }
}
func hoverExit4(_ it: AgentShelfItem?, to p: CGPoint? = nil) {
    pointer4 = p
    guard let it else { return }
    if let e = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: it.window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) { it.mouseExited(with: e) }
}
/// 挪动的半路：每 16ms 记一次各块画着的位置（CG，从右往左），看是不是一帧帧走的、有没有叠在一起
var samples4: [[CGRect]] = []
func sample4(_ c: AgentCard, for d: TimeInterval) {
    samples4 = []
    let end = Date().addingTimeInterval(d)
    let t = Timer(timeInterval: 0.016, repeats: true) { t in
        samples4.append(shelf.strip(for: c.impl)?.shownItems.map(\.screenRectCG) ?? [])
        if Date() > end { t.invalidate() }
    }
    RunLoop.main.add(t, forMode: .common)
}
/// 每一帧：相邻两块之间至少留着缝（不叠；缝 8pt，位置对齐到半个点，半路最窄就是 7.5）、最右边那块贴着右上角
func samplesTidy4() -> Bool {
    samples4.allSatisfy { rs in
        (rs.first.map { abs($0.maxX - (vis.maxX - 12)) < 1.5 } ?? true) && zip(rs, rs.dropFirst()).allSatisfy { r, l in l.maxX <= r.minX - 7.49 }
    }
}
/// 半路上缝最窄的那一帧、最右边那块离右上角最远多少（查不过时看得出是差一点还是真叠上了）
func samplesWorst4() -> String {
    let gap = samples4.flatMap { rs in zip(rs, rs.dropFirst()).map { r, l in r.minX - l.maxX } }.min() ?? 0
    let off = samples4.compactMap { $0.first.map { abs($0.maxX - (vis.maxX - 12)) } }.max() ?? 0
    return String(format: "%d 帧，缝最窄 %.1f，右边最多差 %.1f", samples4.count, gap, off)
}
func rects4(_ c: AgentCard) -> [CGRect] { shelf.strip(for: c.impl).map { s in s.shownItems.map { s.rectCG(of: $0) } } ?? [] }
var rest4: [CGRect] = []
g4(0.3) {
    for (q, app, m) in [("年会场地订好了吗", "com.apple.iWork.Numbers", "订好了，在三楼。"), ("周三的航班定了吗", "com.google.Chrome", "定了 MU5101。"),
                        ("报销流程怎么走", "com.apple.mail", "先填申请单，再找主管签字。")] {
        let c = open4(q, app: app)
        c.setMessage(m)
        c.setRunning(false)
        shelf.touched(c.impl)                       // 看过
        shelf.shelve(c.impl, animated: false)
    }
}
g4(0.4) {
    let a = cards4["报销流程怎么走"]!, b = cards4["周三的航班定了吗"]!
    let its = shelf.strip(for: a.impl)?.shownItems ?? []
    check(order4(a) == ["报销流程怎么走", "周三的航班定了吗", "年会场地订好了吗"] && kinds4(a) == [.dot, .dot, .dot],
          "做完看过的：打头的也只留图标，不占带字的胶囊（\(order4(a)) \(kinds4(a).map { "\($0)" })）")
    check(its.allSatisfy { !$0.showsText && $0.textAlpha < 0.01 && $0.checkShown }, "只有应用图标 + 右下角绿勾，没有主题")
    rest4 = rects4(a)
    geomCheck(rest4.map(\.width) == [44, 44, 44] && abs((rest4.first?.maxX ?? 0) - (vis.maxX - 12)) < 1.5, "三个圆点贴在右上角（\(rest4.map(\.minX))）")
    check(its.allSatisfy { $0.trackingAreas.contains { $0.options.contains([.mouseEnteredAndExited, .activeAlways]) } }, "圆点上有跟踪区（应用在后台也收得到指针进出：activeAlways）")
    snapshotShelf("4a_quiet_icons")
    // 指针停在中间那个上
    hoverEnter4(item4(b))
    sample4(a, for: 0.7)
}
g4(0.06) {
    let a = cards4["报销流程怎么走"]!, b = cards4["周三的航班定了吗"]!
    check(shelf.strip(for: a.impl)?.peekedItem == nil && item4(b)?.showsText == false && (item4(b)?.screenRectCG.width ?? 0) < 44.5, "指针刚停上去（意图延时内）：还不展开")
}
g4(0.7) {
    let a = cards4["报销流程怎么走"]!, b = cards4["周三的航班定了吗"]!, c = cards4["年会场地订好了吗"]!
    guard let s = shelf.strip(for: a.impl), let it = item4(b) else { check(false, "航班那个在右上角"); return }
    check(s.peekedItem === it && it.showsText && it.textAlpha > 0.99 && !it.checkShown && it.kind == .dot,
          "停了一会儿：往左展开成带字的胶囊（主题 +「\(it.status.line)」\(it.status.ind)），绿勾淡掉")
    check(it.topic == "周三的航班定了吗" && it.status.line == "已完成", "展开的写着主题和这一步（\(it.topic) · \(it.status.line)）")
    let r = rects4(a)
    geomCheck(r.map(\.width) == [44, 248, 44] && abs(r[1].maxX - rest4[1].maxX) < 0.5 && abs(r[0].minX - rest4[0].minX) < 0.5 && abs(r[2].maxX - (r[1].minX - 8)) < 0.5,
              "右边不动、往左长到 248，左边那个让开（\(r.map(\.minX))）")
    geomCheck(zip(s.shownItems.map(\.screenRectCG), r).allSatisfy { abs($0.minX - $1.minX) < 0.5 && abs($0.width - $1.width) < 0.5 }, "动画走完：画着的就是排到的位置")
    let mids = samples4.compactMap { $0.count == 3 ? $0[1].width : nil }.filter { $0 > 50 && $0 < 240 }
    check(!mids.isEmpty, "一帧帧变宽（半路 \(mids.prefix(4).map { Int($0) })）")
    geomCheck(samplesTidy4(), "半路也不叠、最右边一直贴着右上角")
    snapshotShelf("4a_hover_expanded")
    // 全屏层转来的触摸：按展开后的位置找块
    let pL = CGPoint(x: r[1].minX + 30, y: r[1].midY)
    check(panel.cardHit(at: pL) == true && shelf.item(at: pL) === it, "全屏层转来的触摸：点在展开出来的那截上也算它")
    check(shelf.item(at: mid4(r[2])) === item4(c) && shelf.item(at: mid4(rest4[2])) === it, "让开的那个按新位置找（原来的地方现在是展开的那个）")
    // 挪到最右边那个：一次换过去
    let p = mid4(r[0])
    hoverExit4(it, to: p)
    hoverEnter4(item4(a))
    rest4 = r
    sample4(a, for: 0.75)
}
g4(0.75) {
    let a = cards4["报销流程怎么走"]!, b = cards4["周三的航班定了吗"]!
    guard let s = shelf.strip(for: a.impl) else { return }
    check(s.peekedItem === item4(a) && item4(b)?.showsText == false && item4(b)?.checkShown == true, "挪到旁边那个：它展开、刚才那个收回（绿勾回来）")
    let r = rects4(a)
    geomCheck(r.map(\.width) == [248, 44, 44] && abs(r[0].maxX - rest4[0].maxX) < 0.5 && abs(r[1].minX - rest4[1].minX) < 0.5 && abs(r[2].minX - rest4[2].minX) < 0.5,
              "一次换过去：新展开的右边、刚才那个的左边、最左边那个都没挪（\(r.map(\.minX))）")
    let p = pointer4 ?? .zero
    geomCheck(samples4.allSatisfy { $0.first?.contains(p) ?? false }, "换的半路指针一直在新展开的那个上（不会被挪走、不来回跳）")
    geomCheck(samplesTidy4(), "换的半路也不叠（\(samplesWorst4())）")
    hoverExit4(item4(a))
}
g4(0.06) {
    let a = cards4["报销流程怎么走"]!
    check(shelf.strip(for: a.impl)?.peekedItem === item4(a), "刚挪开（宽限内）：还展开着")
}
g4(0.55) {
    let a = cards4["报销流程怎么走"]!, c = cards4["年会场地订好了吗"]!
    let its = shelf.strip(for: a.impl)?.shownItems ?? []
    let r = rects4(a)
    check(shelf.strip(for: a.impl)?.peekedItem == nil && its.allSatisfy { !$0.showsText && $0.checkShown }, "挪开：收回成图标、绿勾回来")
    geomCheck(r.map(\.width) == [44, 44, 44] && abs(r[0].maxX - (vis.maxX - 12)) < 1.5 && abs(r[2].minX - (vis.maxX - 12 - 44 * 3 - 16)) < 0.5, "都回到原位（\(r.map(\.minX))）")
    // 划过去（没停住）：不展开
    hoverEnter4(item4(c))
    later(0.05) { hoverExit4(item4(c)) }
}
g4(0.45) {
    let a = cards4["报销流程怎么走"]!
    let s = shelf.strip(for: a.impl)
    check(s?.peekedItem == nil && s?.isMoving == false && rects4(a).map(\.width) == [44, 44, 44], "指针划过去（没停住）：不展开、不闪")
    // 在跑的：排最前，也是圆点（带字的胶囊只留给等你的）
    let r = open4("盯着这次发布", app: "com.apple.mail")
    r.upsertTool(id: "t1", title: "等构建：第 3 步", kind: .execute, status: "in_progress", detail: nil)
    shelf.shelve(r.impl, animated: false)
}
g4(0.4) {
    let a = cards4["报销流程怎么走"]!, r = cards4["盯着这次发布"]!
    check(order4(a) == ["盯着这次发布", "报销流程怎么走", "周三的航班定了吗", "年会场地订好了吗"] && kinds4(a) == [.dot, .dot, .dot, .dot]
          && item4(r)?.showsText == false && item4(r)?.ring.ring == .run, "在跑的照旧排最前、是圆点（彩虹环），做完看过的是图标（\(kinds4(a).map { "\($0)" })）")
    rest4 = rects4(a)
    hoverEnter4(item4(r))
}
g4(0.4) {
    let a = cards4["报销流程怎么走"]!, r = cards4["盯着这次发布"]!
    check(shelf.strip(for: a.impl)?.peekedItem === item4(r) && item4(r)?.showsText == true && item4(r)?.status.line.hasPrefix("等构建：第 3 步") == true, "指针停在在跑的圆点上：展开看主题和这一步（\(item4(r)?.status.line ?? "-")）")
    hoverExit4(item4(r), to: nil)
}
g4(0.6) {
    let a = cards4["报销流程怎么走"]!
    check(shelf.strip(for: a.impl)?.peekedItem == nil && rects4(a) == rest4, "挪开：收回圆点，都回到原位")
    hoverEnter4(item4(a))
}
g4(0.6) {
    let a = cards4["报销流程怎么走"]!
    guard let it = item4(a) else { return }
    let r = rects4(a)
    check(shelf.strip(for: a.impl)?.peekedItem === it && kinds4(a) == [.dot, .dot, .dot, .dot], "旁边的圆点照样能停上去展开")
    geomCheck(r.map(\.width) == [44, 248, 44, 44] && abs(r[1].maxX - rest4[1].maxX) < 0.5 && abs(r[0].minX - rest4[0].minX) < 0.5, "往左展开，右边在跑的那个不动（\(r.map(\.minX))）")
    snapshotShelf("4a_hover_next_to_capsule")
    // 展开着的：全屏层转来的长按（按在展开出来的那截上）= 任务面板
    check(panel.touchHoldBegan(at: CGPoint(x: r[1].minX + 30, y: r[1].midY)), "全屏层长按展开着的那个：接住")
    panel.touchHoldEnded(at: .zero)
    check(shelf.taskPanel?.isOpen == true && a.impl.dock == .shelf, "按住展开着的：任务面板（不展开）")
    shelf.closePanel()
}
g4(0.4) {
    let a = cards4["报销流程怎么走"]!
    guard let it = item4(a) else { return }
    check(shelf.strip(for: a.impl)?.peekedItem === it, "任务面板收起后指针还在：还展开着")
    // 点展开着的（点在胶囊正中，原来圆点那块之外）：展开完整卡
    click4(it)
    check(a.impl.dock == .expanded && !a.impl.compact && shelf.strip(for: a.impl)?.peekedItem == nil, "点展开着的那个：展开完整卡")
    hoverExit4(it)                  // 指针去了展开的卡上
}
w4("报销那张展开", 3) { cards4["报销流程怎么走"].map { $0.impl.window.isVisible && !$0.impl.animBusy } ?? false }
g4(0.4) {
    let a = cards4["报销流程怎么走"]!
    a.impl.close(animated: false)
}
g4(0.5) {
    // 减弱动态效果：位置直接到，字 150ms 淡入淡出
    AgentShellStyle.reduceMotionOverride = true
    let b = cards4["周三的航班定了吗"]!
    rest4 = rects4(b)
    hoverEnter4(item4(b))
}
g4(0.2) {
    let b = cards4["周三的航班定了吗"]!
    let s = shelf.strip(for: b.impl)
    let w = item4(b)?.screenRectCG.width ?? 0
    check(s?.peekedItem === item4(b) && s?.isMoving == false && abs(w - 248) < 0.5, "减弱动态效果：过了意图延时直接展开到 248，不滑（\(Int(w))）")
    hoverExit4(item4(b))
}
g4(0.26) {
    let b = cards4["周三的航班定了吗"]!
    check(shelf.strip(for: b.impl)?.peekedItem == nil && rects4(b) == rest4 && shelf.strip(for: b.impl)?.isMoving == false, "减弱动态效果：挪开直接收回原位")
    AgentShellStyle.reduceMotionOverride = nil
    for c in shelf.convs { c.close(animated: false) }
}
g4(0.5) {
    check(shelf.convs.isEmpty && shelf.allStrips.allSatisfy { $0.shownItems.isEmpty }, "⑮ 收尾：都关掉了")
}

// ================= 4b：主会话的锚、「接着问 · 带上了 …」+「改成新对话」、回到检查点、接着问时拿到手边 =================
// 去哪由 Coordinator 按 AgentRouter 定（判断逻辑在 RouteTests）；这里测外壳那边：锚 / 钉 / 关三个独立圆钮、锁定主会话（同时只有一个、
// 胶囊上「主」、关掉解除）、接进来那一轮过程块第一行 +「改成新对话」回调、dropRounds 回到检查点（结论、卡片栏、往前 N 轮都回去，
// 那一轮的权限作废）、收着 / 归档 / 右上角展开着的对话拿到手边（长按处附近；手边那张有内容的让位）
var flow4b: [FlowStep] = []
func g4b(_ d: TimeInterval, _ b: @escaping () -> Void) { flow4b.append(.pause(d, b)) }
func w4b(_ what: String, _ timeout: TimeInterval = 6, _ cond: @escaping () -> Bool) { flow4b.append(.wait(what, timeout, cond)) }
var splits4b = 0
var perm4b: [String?] = []
var cp4b = 0
let via4b = AgentRoundVia(label: "拿不准 · 先接着问", place: "Numbers「Q4 预算」", tone: .unsure, bundleID: "com.apple.iWork.Numbers")
/// 长按的地方（接着问时卡片拿到这附近）
var hand4b: CGPoint { CGPoint(x: vis.minX + 560, y: vis.minY + 180) }
func near4b(_ sh: AgentCardShell, _ p: CGPoint) -> Bool {
    let f = sh.columnFrameCG
    return abs(f.minY - (p.y + AgentShellMetrics.gapToPoint)) < 1.5 && abs(f.midX - p.x) < 1.5
}
func srgb(_ c: CGColor?) -> NSColor? { c.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) } }

g4b(0.3) {
    log("—— 4b：主会话的锚、接着问、改成新对话 ——")
    shelf.enabled = true
    clockOffset = 0
    AgentShelf.now = { CACurrentMediaTime() + clockOffset }
    shelf.timing = AgentShelfTiming()
    shelf.timing.quickReply = 3600        // 4b 不测长任务收走（真的时钟在走：带工具的卡别半路被收掉；4a 的 ⑱ 测）
    setPrefs4(fade: 10, archive: 30)
    let a = open4("帮我写这次的纪要", at: CGPoint(x: vis.minX + 360, y: vis.minY + 200))
    a.setMessage("写好了初稿：登录页改版、崩溃修复两段。")
    a.setRunning(false)
}
g4b(0.4) {
    let a = cards4["帮我写这次的纪要"]!, sh = a.impl
    let p = sh.pill.frame, m = sh.mainBlock.frame, pin = sh.pinBlock.frame, mn = sh.minBlock.frame, x = sh.closeBlock.frame
    check(abs(m.minX - (p.maxX + 8)) < 0.5 && abs(pin.minX - (m.maxX + 8)) < 0.5 && abs(mn.minX - (pin.maxX + 8)) < 0.5 && abs(x.minX - (mn.maxX + 8)) < 0.5,
          "问题胶囊右端四个独立圆钮，顺序 锚 / 钉 / 收 / 关，间距 8pt（\(m.minX - p.maxX)、\(pin.minX - m.maxX)、\(mn.minX - pin.maxX)、\(x.minX - mn.maxX)）")
    check(abs(x.maxX - p.minX - AgentShellMetrics.column) < 0.5 && abs(p.width - 184) < 0.5, "关在最右（和中间一列右边齐）、问题胶囊变短成 184pt（\(p.width)）")
    check([m, pin, mn, x].allSatisfy { abs($0.midY - p.midY) < 0.5 && $0.width == 36 && $0.height == 36 }, "四个圆钮都是 36pt、和问题胶囊居中对齐")
    check(hasButton("设为主会话", in: sh.window) && hasButton("钉住", in: sh.window) && hasButton("收到右上角", in: sh.window) && hasButton("关闭", in: sh.window),
          "无障碍：设为主会话 / 钉住 / 收到右上角 / 关闭")
    check(!a.isMain && !sh.mainBlock.button.isOn && sh.mainBlock.button.toolTip?.contains("之后在别的窗口长按") == true, "锚没锁定：提示说清楚是干什么的")
    check(sh.hits(mid4(ScreenGeometry.toCG(sh.window.convertToScreen(sh.mainBlock.convert(sh.mainBlock.bounds, to: nil))))), "锚算卡片（全屏层转来的轻点按块判断）")
    let c = sh.columnFrameCG
    snapshotParts(shellParts(sh), "4b_header_unlocked", crop: CGRect(x: c.minX, y: c.minY, width: c.width, height: AgentShellMetrics.row))
    check(press("设为主会话", in: sh.window), "点锚")
}
g4b(0.35) {
    let a = cards4["帮我写这次的纪要"]!, sh = a.impl
    check(a.isMain && sh.mainBlock.button.isOn && shelf.mainConv === sh, "锁定为主会话")
    check(hasButton("取消主会话", in: sh.window) && sh.mainBlock.button.toolTip == "取消主会话", "锁定后按钮写「取消主会话」")
    let bg = srgb(sh.mainBlock.button.layer?.backgroundColor), pinBg = srgb(sh.pinBlock.button.layer?.backgroundColor)
    check(bg.map { $0.alphaComponent > 0.99 && $0.redComponent > 0.99 && $0.greenComponent > 0.99 } == true, "锁定的锚：白底（和钉住的浅灰底分开）")
    check(sh.mainBlock.button.isOn && pinBg.map { $0.alphaComponent < 0.01 } == true, "钉住没开：透明底")
    check(shelf.noticeLog.last == "设为主会话：之后在任何窗口长按，都接着这个对话问；说「新开一个」才另开", "提示一句（\(shelf.noticeLog.last ?? "-")）")
    check(sh.closeBlock.button.accessibilityLabel() == "关闭", "主会话做完了：关闭钮照常是「关闭」（关掉 = 解除）")
    let c = sh.columnFrameCG
    snapshotParts(shellParts(sh), "4b_header_buttons", crop: CGRect(x: c.minX, y: c.minY, width: c.width, height: AgentShellMetrics.row))
    // 又开了一个对话：主会话收到右上角（不关）
    let b = open4("把这几个 Q4 预算的数整理一下", at: CGPoint(x: vis.minX + 380, y: vis.minY + 260), app: "com.apple.iWork.Numbers")
    b.setMessage("整理好了：差旅、设备、培训三项。")
    b.setRunning(false)
    b.conversationKey = "conv-q4"
}
w4b("主会话收到右上角", 3) { cards4["帮我写这次的纪要"].map { !$0.impl.window.isVisible && (item4($0)?.alphaValue ?? 0) > 0.9 } ?? false }
g4b(0.2) {
    let a = cards4["帮我写这次的纪要"]!, b = cards4["把这几个 Q4 预算的数整理一下"]!
    check(a.impl.dock == .shelf && item4(a)?.showsMain == true, "主会话的胶囊左上角一个「主」")
    snapshotShelf("4b_main_capsule")
    check(press("设为主会话", in: b.impl.window), "在另一张上点锚")
    check(b.isMain && !a.isMain && shelf.mainConv === b.impl, "同时只有一个：锁另一个就换过去")
    check(item4(a)?.showsMain == false, "原来那个胶囊上的「主」跟着去掉")
    check(press("关闭", in: b.impl.window), "主会话做完了点「关闭」")
}
g4b(0.35) {
    let b = cards4["把这几个 Q4 预算的数整理一下"]!
    check(b.impl.isClosing && !b.isMain && shelf.mainConv == nil, "关掉主会话 = 解除锁定")
    check(shelf.recent.first?.key == "conv-q4", "关掉的进「最近」，带着对话记录的 id（接着问关掉不久的对话时认得是哪个）")
    shelf.dropRecent(key: "conv-q4")
    check(!shelf.recent.contains { $0.key == "conv-q4" }, "按 id 从「最近」里拿掉（在手边重新打开了）")
    // 接着问：收着的对话拿到手边（长按处附近），从胶囊飞过去
    let a = cards4["帮我写这次的纪要"]!
    a.bringToHand(near: hand4b)
    check(a.impl.dock == .float && !a.impl.compact, "接着问收着的对话：回到手边（完整卡）")
    check(AgentShellStyle.reduceMotion || a.impl.animBusy, "从胶囊沿弧线飞过去")
}
w4b("纪要飞到手边", 3) { cards4["帮我写这次的纪要"].map { !$0.impl.animBusy && $0.impl.window.isVisible && $0.impl.window.alphaValue > 0.99 } ?? false }
g4b(0.3) {
    let a = cards4["帮我写这次的纪要"]!
    geomCheck(near4b(a.impl, hand4b), "放在长按处下方 24pt、左右居中（\(a.impl.columnFrameCG) / \(hand4b)）")
    check(item4(a) == nil && a.impl.wantsOutsideClicks, "胶囊架上没有它了；在手边照常管点别处")
    // 再问一轮（带一张结果卡），然后从别的窗口长按接进来一句
    a.appendUser("再加一段下周计划")
    a.setRunning(true)
    a.setMessage("加好了。" + block(RES("plan", "下周计划", "3 条")))
    a.setRunning(false)
}
g4b(0.3) {
    let a = cards4["帮我写这次的纪要"]!
    check(nowRows(a.impl) == ["plan"], "第二轮的结果卡在清单里（\(nowRows(a.impl))）")
    cp4b = a.roundCount
    check(cp4b == 2, "检查点：接进来之前有 2 轮")
    a.onSplit = { splits4b += 1 }
    a.appendUser("把 Q4 预算这几个数也加进去")
    a.setRunning(true)
    a.markContinued(via4b)
    a.upsertTool(id: "x1", title: "读表格：Q4 预算", kind: .read, status: "in_progress", detail: nil)
    a.askPermission(title: "允许改纪要草稿？", detail: "写进 Mail 草稿", options: [(id: "allow_once", name: "允许一次", kind: "allow_once"), (id: "reject_once", name: "拒绝", kind: "reject_once")]) { perm4b.append($0) }
}
g4b(0.45) {
    let a = cards4["帮我写这次的纪要"]!, sh = a.impl
    check(sh.process.viaLine == "拿不准 · 先接着问 · 带上了 Numbers「Q4 预算」的内容", "过程块第一行：拿不准 · 先接着问 · 带上了 Numbers「Q4 预算」的内容（\(sh.process.viaLine ?? "-")）")
    check(visibleTexts(in: sh.window).contains("拿不准 · 先接着问 · 带上了 Numbers「Q4 预算」的内容"), "那一行看得见")
    check(hasButton("改成新对话", in: sh.window), "那一行右边「改成新对话」")
    let row = sh.process.splitButton.convert(sh.process.splitButton.bounds, to: sh.process)
    let title = sh.process.convert(sh.process.contentView.bounds, from: sh.process.contentView)
    check(row.minY - title.minY < 30, "在过程块最上面（运行中的标题在它下面）")
    check(a.roundCount == 3 && nowRows(sh).contains("plan") && isEarlier("plan", sh) == true, "新的一轮；上一轮的结果卡带着（归在「之前几轮」）")
    snapshotParts(shellParts(sh), "4b_carried_row")
    a.markContinued(AgentRoundVia(label: "主会话 · 接着问", place: "Safari「Swift 并发入门」", tone: .main, bundleID: "com.apple.Safari"))
}
g4b(0.35) {
    let a = cards4["帮我写这次的纪要"]!, sh = a.impl
    check(sh.process.viaLine == "主会话 · 接着问 · 带上了 Safari「Swift 并发入门」的内容", "主会话接进来的：「主会话 · 接着问」")
    snapshotParts(shellParts(sh), "4b_carried_row_main")
    a.markContinued(via4b)
}
g4b(0.3) {
    let a = cards4["帮我写这次的纪要"]!, sh = a.impl
    check(press("改成新对话", in: sh.window) && splits4b == 1, "点「改成新对话」→ 交给调用方（停掉这一轮、回滚、在原处另开）")
    check(a.isRunning, "外壳自己不停也不回滚（等调用方停下这一轮）")
    // 调用方：会话报这一轮停下了 → 回到检查点
    a.setRunning(false)
    a.dropRounds(from: cp4b)
    check(a.roundCount == 2 && a.lastQuestion == "再加一段下周计划", "回到接进来之前：2 轮，这一轮的问题是「再加一段下周计划」")
    check(sh.current.conclusion == "加好了。" && sh.process.viaLine == nil && !hasButton("改成新对话", in: sh.window), "结论回到原来的，「接着问 …」那一行没了")
    check(perm4b == [nil], "被拆走那一轮还在等确认的权限：作废（回调 nil）")
    check(sh.history.items.count == 1 && sh.history.items.first?.question == "帮我写这次的纪要", "往前 1 轮（不含拆走的）")
    a.dropRounds(from: 0)
    a.dropRounds(from: 9)
    check(a.roundCount == 2, "首问那轮去不掉、越界不动")
}
g4b(0.35) {
    let a = cards4["帮我写这次的纪要"]!, sh = a.impl
    check(sh.pill.question == "再加一段下周计划", "问题胶囊换回原来的问题")
    check(nowRows(sh) == ["plan"] && isEarlier("plan", sh) == false, "清单回到原来的（那张又是这一轮的）")
    snapshotParts(shellParts(sh), "4b_after_split")
    // 归档的对话也能接着问：先收起来、30 分钟没碰归档
    let c = open4("这段代码什么意思", at: CGPoint(x: vis.minX + 320, y: vis.minY + 320), app: "com.apple.dt.Xcode")
    c.setMessage("是一个计数器 actor：并发访问时自动排队。")
    c.setRunning(false)
    c.impl.touched()
    shelf.shelve(c.impl)
}
w4b("两张都收到右上角", 3) { ["帮我写这次的纪要", "这段代码什么意思"].allSatisfy { q in cards4[q].map { !$0.impl.window.isVisible && !$0.impl.animBusy } ?? false } }
g4b(0.2) {
    let a = cards4["帮我写这次的纪要"]!, c = cards4["这段代码什么意思"]!
    check(a.impl.dock == .shelf, "开新对话：手边那张有内容的收到右上角")
    ff(1801)
    check(c.impl.dock == .archived, "30 分钟没碰：归档")
    c.bringToHand(near: hand4b)
    check(c.impl.dock == .float && shelf.archived.isEmpty, "接着问归档的对话：拿到手边")
}
w4b("归档的淡入", 3) { cards4["这段代码什么意思"].map { $0.impl.window.isVisible && $0.impl.window.alphaValue > 0.99 } ?? false }
g4b(0.3) {
    let a = cards4["帮我写这次的纪要"]!, c = cards4["这段代码什么意思"]!
    geomCheck(near4b(c.impl, hand4b), "归档的也放在长按处附近（\(c.impl.columnFrameCG)）")
    shelf.expand(a.impl, auto: false)
}
w4b("纪要在右上角展开", 3) { cards4["帮我写这次的纪要"].map { $0.impl.dock == .expanded && !$0.impl.animBusy && $0.impl.window.isVisible } ?? false }
g4b(0.3) {
    let a = cards4["帮我写这次的纪要"]!, c = cards4["这段代码什么意思"]!
    let p = CGPoint(x: vis.minX + 420, y: vis.minY + 240)
    a.bringToHand(near: p)
    check(a.impl.dock == .float, "接着问右上角展开着的：拿到手边")
    check(c.impl.dock == .shelf, "手边那张有内容的给它让位：收到右上角")
}
w4b("展开的飞到手边", 3) { cards4["帮我写这次的纪要"].map { !$0.impl.animBusy && $0.impl.window.isVisible && $0.impl.window.alphaValue > 0.99 } ?? false }
g4b(0.3) {
    let a = cards4["帮我写这次的纪要"]!
    geomCheck(near4b(a.impl, CGPoint(x: vis.minX + 420, y: vis.minY + 240)), "放在长按处附近（\(a.impl.columnFrameCG)）")
    let before = a.impl.columnFrameCG
    a.bringToHand(near: hand4b)
    check(a.impl.dock == .float && a.impl.columnFrameCG == before, "已经在手边的：不挪")
    for c in shelf.convs { c.close(animated: false) }
}
g4b(0.4) {
    check(shelf.convs.isEmpty && !panel.hasVisibleCard && shelf.mainConv == nil, "4b：都关掉了")
    AgentShelf.now = { CACurrentMediaTime() }
}

// ================= 5b：插入到发起时的输入框、「接着问 · 带上了 …」折成 2 行、减弱动态效果马上换 =================
// 插入用假的 onInsert（代替 Coordinator 按 AgentInsertFlow 接的 VoiceTyping）：记下插了什么，按 plan5 回结果
var flow5b: [FlowStep] = []
func g5(_ d: TimeInterval, _ b: @escaping () -> Void) { flow5b.append(.pause(d, b)) }
func w5(_ what: String, _ timeout: TimeInterval = 4, _ cond: @escaping () -> Bool) { flow5b.append(.wait(what, timeout, cond)) }
enum Plan5 { case ok, elsewhere, notFound, failed }
var plan5: Plan5 = .ok
var inserted5: [String] = []
var undone5 = 0
var undoOK5 = true
var followUps5: [String] = []
var sent5: [String] = []
var cards5: [String: AgentCard] = [:]
let draftJSON5 = #"{"id":"reply","type":"draft","title":"回复 Hanne","icon":"com.apple.mail","tones":[{"name":"简短","text":"收到，周三见！"},{"name":"正式","text":"Hanne 你好，邀请已收到，周三 19:30 我会准时参加。"}]}"#
let formal5 = "Hanne 你好，邀请已收到，周三 19:30 我会准时参加。"
func open5(_ q: String, target: AgentInsertTarget?, at p: CGPoint) -> AgentCard {
    let c = panel.openAgentCard(question: q, near: p, agentName: "Codex", appBundleID: "com.apple.mail")
    c.insertTarget = target
    c.impl.timing.insertNote = 0.6
    c.onFollowUp = { followUps5.append($0) }
    c.onCardAction = { sent5.append($0) }
    c.onInsert = { [weak c] text, done in
        inserted5.append(text)
        let app = c?.insertTarget?.app ?? "?"
        later(0.1) {     // AX 插入要一会儿：先转圈
            switch plan5 {
            case .ok, .elsewhere:
                done(.inserted(app: app, elsewhere: plan5 == .elsewhere, undo: { finish in undone5 += 1; later(0.05) { finish(undoOK5) } }))
            case .notFound: done(.copied(nil))
            case .failed: done(.copied("没能插进去"))
            }
        }
    }
    c.setRunning(true)
    cards5[q] = c
    return c
}
func texts5(_ c: AgentCard) -> [String] { visibleTexts(in: c.impl.rail.window) }
func st5(_ c: AgentCard, _ id: String = "reply") -> AICardState? { c.impl.current.states[id] }
func pasteboard5() -> String? { NSPasteboard.general.string(forType: .string) }

g5(0.3) {
    log("—— 5b：插入到发起时的输入框 ——")
    for c in shelf.convs { c.close(animated: false) }
    shelf.enabled = false
    AgentShelf.now = { CACurrentMediaTime() }
    // 纯逻辑：写作类要求、「插进去」的说法
    for q in ["帮我回一下 Hanne", "写一封请假邮件", "把这段翻译成英文", "改写得正式一点", "起草一份纪要", "回复他说周五可以", "Reply to Mia: sounds good", "draft a thank-you note", "怎么回比较好"] {
        check(AgentCardShell.isWritingRequest(q), "写作类要求：\(q)")
    }
    for q in ["这封邮件讲了什么", "这段代码是谁写的", "这份文档写了什么", "这个函数写在哪个文件", "明天天气怎么样", "把会议改到周四"] {
        check(!AgentCardShell.isWritingRequest(q), "不是写作类要求：\(q)")
    }
    for t in ["插进去", "插进去吧。", " 就这么回 ", "就这样回复吧", "插入", "帮我插进去", "插到输入框里"] { check(AgentCardShell.isInsertCommand(t), "本地插入的说法：「\(t)」") }
    for t in ["插进去一句我会晚到", "再短一点", "插入一张表格", "就这么办"] { check(!AgentCardShell.isInsertCommand(t), "不是插入的说法（照常发给 Agent）：「\(t)」") }
    check(AICardProtocol.agentGuide.contains("TapKite 自己加") && AICardProtocol.agentGuide.contains("不用写 copy / insert"), "给 Agent 的说明：草稿卡的插入 / 复制 TapKite 自己加，不用写")

    // 纯逻辑：AICard.withInsertActions（显示前改写草稿卡的按钮）
    var d = AICard(id: "d", type: .draft, title: "回复")
    d.tones = [AICardTone(name: "简短", text: "好")]
    let a1 = d.withInsertActions(target: "Mail", inserted: nil)
    check(a1.actions.map(\.title) == ["插入到 Mail", "复制"] && a1.actions[0].style == .primary && a1.actions[0].kind == .insert && a1.actions.allSatisfy { $0.tapkite != nil },
          "有输入框：主按钮「插入到 Mail」+「复制」（TapKite 加的）")
    check(!a1.isDecision, "草稿卡的插入主按钮不算拍板：还是结果卡")
    check(a1.withInsertActions(target: "Mail", inserted: nil) == a1, "再算一遍结果一样（先去掉上次加的）")
    let a2 = a1.withInsertActions(target: nil, inserted: nil)
    check(a2.actions.map(\.title) == ["复制"] && a2.actions[0].style == .primary && a2.actions[0].kind == .insert, "没有输入框：只有主按钮「复制」")
    let a3 = a1.withInsertActions(target: "Mail", inserted: AICardInserted(key: "a0", line: "已插入到 Mail", undoable: true))
    check(a3.actions.map(\.title) == ["插入到 Mail", "撤销"] && a3.actions[0].done == "已插入到 Mail" && a3.actions[1].tapkite == .undo && a3.actions[1].style == .tertiary,
          "插进去了：插入那个写「已插入到 Mail」，「复制」那一格换成「撤销」（key 不变）")
    var e = d
    e.actions = [AICardAction(title: "发送给 Hanne", kind: .agent, style: .primary, say: "发出去"), AICardAction(title: "插入", kind: .insert, text: "好")]
    let a4 = e.withInsertActions(target: "Notes", inserted: nil)
    check(a4.actions.map(\.title) == ["发送给 Hanne", "插入到 Notes", "复制"] && a4.actions[1].tapkite == nil && a4.actions[2].tapkite == .copy,
          "Agent 自己写了插入：改名「插入到 Notes」，不再加一个；Agent 的按钮 key 不变")
    check(a4.isDecision, "Agent 自己写了要拍板的主按钮（发送）：照样是决策卡")
    var g = d
    g.actions = [AICardAction(title: "复制", kind: .copy)]
    check(g.withInsertActions(target: nil, inserted: nil).actions.count == 1, "没有输入框、Agent 已经写了复制：不再加")
    check(g.withInsertActions(target: "Mail", inserted: nil).actions.map(\.title) == ["复制", "插入到 Mail"], "有输入框、Agent 写了复制：只加插入（排在后面）")

    // 纯逻辑：AgentInsertFlow（Coordinator 用它接 VoiceTyping）的先后和兜底
    final class FF {
        var alive = true, value: String?, web = false
        let app: String
        init(_ app: String, _ v: String?) { self.app = app; value = v }
    }
    var focused: FF?
    var keyZ = 0
    var fail: String?
    let flow = AgentInsertFlow<FF>(
        alive: { $0.alive },
        focused: { _ in focused },
        read: { $0.web ? nil : $0.value },
        insert: { t, f in
            if let e = fail { return (false, e) }
            f.value = (f.value ?? "") + t
            return (true, "ax")
        },
        write: { v, f in f.value = v; return true },
        undoKey: { _ in keyZ += 1; return true },
        appName: { $0.app })
    let o = FF("Mail", "Hi ")
    if case .inserted(let f, let app, let elsewhere, let before) = flow.run("好的", origin: o) {
        check(f === o && app == "Mail" && !elsewhere && before == "Hi " && o.value == "Hi 好的", "原来的输入框还在：插回去，记下插入前的全文")
        check(flow.undo("好的", field: f, before: before) && o.value == "Hi " && keyZ == 0, "撤销：只多了插进去的那段 → 整段写回，不发 ⌘Z")
        _ = flow.run("好的", origin: o)
        o.value = (o.value ?? "") + "！"
        check(flow.undo("好的", field: o, before: "Hi ") && keyZ == 1 && o.value == "Hi 好的！", "插进去以后又打了字：不整段写回（会丢掉后来打的），发 ⌘Z")
    } else { check(false, "原来的输入框还在：插回去") }
    o.alive = false
    let other = FF("Mail", "")
    focused = other
    if case .inserted(let f, _, let elsewhere, _) = flow.run("收到", origin: o) {
        check(f === other && elsewhere && other.value == "收到", "原来的输入框不在了：插到那个应用现在聚焦的输入框")
    } else { check(false, "原来的输入框不在了：插到现在聚焦的") }
    focused = nil
    if case .notFound = flow.run("收到", origin: o) { check(true, "原来的不在、也没有聚焦的输入框：没找到（外壳复制）") } else { check(false, "没找到") }
    if case .notFound = flow.run("收到", origin: nil) { check(true, "发起时不在输入框上：没找到") } else { check(false, "没有输入框") }
    o.alive = true
    fail = "failed:target-gone"
    focused = other
    if case .notFound = flow.run("x", origin: o) { check(true, "插的时候才发现不在了、再找聚焦的也插不进：没找到") } else { check(false, "插时不在") }
    fail = "failed:modifiers-held"
    if case .failed(let m) = flow.run("x", origin: o) { check(m == "failed:modifiers-held", "别的原因没插成：报原因（外壳复制、说没能插进去）") } else { check(false, "别的失败") }
    fail = nil
    let web = FF("Chrome", "abc")
    web.web = true
    if case .inserted(_, _, _, let before) = flow.run("d", origin: web) {
        let z = keyZ
        check(before == nil && flow.undo("d", field: web, before: before) && keyZ == z + 1, "网页输入框读不到全文：撤销发 ⌘Z")
    } else { check(false, "网页输入框") }
    check(AgentInsertFlow<FF>.canRestore(current: "ab好的c", before: "abc", inserted: "好的"), "插在中间：能整段写回")
    check(AgentInsertFlow<FF>.canRestore(current: "a b", before: "ab", inserted: "\n"), "键入时换行变成空格：只比长度和两头")
    check(!AgentInsertFlow<FF>.canRestore(current: "ab好的cX", before: "abc", inserted: "好的"), "后来又改过：不能整段写回")

    // 在回复框上问 → 草稿卡
    let a = open5("帮我回一下 Hanne", target: AgentInsertTarget(app: "Mail", frame: nil), at: CGPoint(x: vis.minX + 380, y: vis.minY + 200))
    a.setMessage("写好了，检查一下就能发。" + block(draftJSON5))
    a.setRunning(false)
}
g5(0.45) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(sh.rail.window.isVisible && sh.rail.folder.rowIDs == ["reply"] && openRow("reply", sh), "草稿卡在清单里，点开它")
    check(hasButton("插入到 Mail", in: sh.rail.window) && hasButton("复制", in: sh.rail.window), "在输入框上问的：主按钮「插入到 Mail」+「复制」（Agent 没写，TapKite 加的）")
    check(sh.railModel().results.map(\.id) == ["reply"] && sh.railModel().top.isEmpty && place("reply", sh) == .now, "草稿卡是结果卡（插入不算拍板）：不算等你拍板")
    check(sh.current.cards["reply"]?.actions.first?.style == .primary, "插入是主按钮（白底）")
    check(sh.conclusion.insertButton.isHidden, "有草稿卡：结论行不另给插入")
    snapshotParts(shellParts(sh), "5b_draft_insert")
    check(press("换个语气", in: sh.rail.window), "点「换个语气」")
}
g5(0.25) {
    let sh = cards5["帮我回一下 Hanne"]!.impl
    check(press("换成正式", in: sh.rail.window), "换成「正式」")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(st5(a)?.tone == 1, "选中的是「正式」")
    check(press("插入到 Mail", in: sh.rail.window), "点「插入到 Mail」")
    check(inserted5.last == formal5, "插的是选中语气那段（\(inserted5.last ?? "-")）")
    check(texts5(a).contains("插入中…") && st5(a)?.busy.isEmpty == false, "插的时候按钮转圈「插入中…」")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(texts5(a).contains("已插入到 Mail") && hasButton("撤销", in: sh.rail.window), "插进去了：「✓ 已插入到 Mail」+「撤销」")
    check(!hasButton("复制", in: sh.rail.window), "「复制」那一格换成了「撤销」")
    check(st5(a)?.inserted?.undoable == true && st5(a)?.usedAt == nil && place("reply", sh) == .now, "草稿卡插过了也留在「现状」（能撤销）")
    check(sh.hiddenContext(includeLedger: true)?.contains("点了「插入到 Mail」") == true, "账本里告诉 Agent：点了「插入到 Mail」")
    check(sent5.isEmpty && followUps5.isEmpty, "插入是本地做的：什么都没发给 Agent")
    snapshotParts(shellParts(sh), "5b_inserted")
    check(press("撤销", in: sh.rail.window), "点「撤销」")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(undone5 == 1, "撤销交给调用方（恢复插入前的文本 / ⌘Z）")
    check(hasButton("插入到 Mail", in: sh.rail.window) && hasButton("复制", in: sh.rail.window) && !hasButton("撤销", in: sh.rail.window), "撤销了：回到「插入到 Mail」+「复制」")
    check(st5(a)?.inserted == nil && st5(a)?.done.isEmpty == true, "状态清掉")
    check(press("插入到 Mail", in: sh.rail.window), "再插一次")
}
g5(0.3) {
    let sh = cards5["帮我回一下 Hanne"]!.impl
    undoOK5 = false
    check(press("撤销", in: sh.rail.window), "点撤销（这次撤不回去）")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(texts5(a).contains("重试") && st5(a)?.failed == "没能撤销" && st5(a)?.inserted?.undoable == true, "撤销没成：按钮琥珀「重试」，还是插着的样子")
    undoOK5 = true
    check(press("撤销", in: sh.rail.window), "再点一次")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(undone5 == 3 && st5(a)?.inserted == nil && st5(a)?.failed == nil && hasButton("插入到 Mail", in: sh.rail.window), "撤销成了：琥珀去掉，回到插入")
    plan5 = .elsewhere
    check(press("插入到 Mail", in: sh.rail.window), "原来的输入框不在了，再插")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(texts5(a).contains("已插入到 Mail 现在的输入框"), "插到那个应用现在聚焦的输入框：「已插入到 Mail 现在的输入框」")
    snapshotParts(shellParts(sh), "5b_inserted_elsewhere")
    _ = press("撤销", in: sh.rail.window)
}
g5(0.3) {
    let sh = cards5["帮我回一下 Hanne"]!.impl
    plan5 = .notFound
    NSPasteboard.general.clearContents()
    check(press("插入到 Mail", in: sh.rail.window), "哪儿都插不进去")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(pasteboard5() == formal5, "没找到能插入的地方：复制了选中语气那段")
    check(texts5(a).contains("已复制，没找到能插入的地方") && !hasButton("撤销", in: sh.rail.window), "按钮上「已复制，没找到能插入的地方」，没有撤销")
    snapshotParts(shellParts(sh), "5b_copied_fallback")
}
w5("「已复制…」一会儿换回插入") { cards5["帮我回一下 Hanne"].map { st5($0)?.inserted == nil && !texts5($0).contains("已复制，没找到能插入的地方") } ?? false }
g5(0.1) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(hasButton("插入到 Mail", in: sh.rail.window) && st5(a)?.done.isEmpty == true, "换回「插入到 Mail」")
    plan5 = .ok
    // 输入胶囊里打「插进去吧。」：按插入，不发给 Agent
    let n = inserted5.count
    let f = sh.capsule.field
    f.stringValue = "插进去吧。"
    f.sendAction(f.action, to: f.target)
    check(inserted5.count == n + 1 && inserted5.last == formal5, "输入胶囊里说「插进去」：按最近那张草稿卡的插入")
    check(followUps5.isEmpty && sent5.isEmpty, "「插进去」不发给 Agent")
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    check(texts5(a).contains("已插入到 Mail"), "插进去了")
    let n = inserted5.count
    let f = sh.capsule.field
    f.stringValue = "就这么回"
    f.sendAction(f.action, to: f.target)
    check(inserted5.count == n && followUps5.isEmpty, "已经插过了再说「就这么回」：不重复插，也不发给 Agent")
    check(a.handleLocalCommand("插进去"), "语音追问说「插进去」：调用方先问 handleLocalCommand，本地办了")
    f.stringValue = "再短一点"
    f.sendAction(f.action, to: f.target)
    check(followUps5 == ["再短一点"], "别的话照常发给 Agent")
    _ = press("撤销", in: sh.rail.window)
}
g5(0.3) {
    let a = cards5["帮我回一下 Hanne"]!, sh = a.impl
    // 接着问时在另一个输入框上长按：之后插到那里
    a.insertTarget = AgentInsertTarget(app: "备忘录", frame: nil)
    sh.flush(animated: false)
    check(hasButton("插入到 备忘录", in: sh.rail.window) && !hasButton("插入到 Mail", in: sh.rail.window), "发起的输入框换了：按钮跟着改名「插入到 备忘录」")
    // 不在输入框上问的：主按钮「复制」
    let b = open5("帮我写个请假条", target: nil, at: CGPoint(x: vis.minX + 420, y: vis.minY + 240))
    b.setMessage("写好了。" + block(#"{"id":"leave","type":"draft","title":"请假条","tones":[{"name":"正式","text":"王经理：我因家中有事，周五请假一天。"}]}"#))
    b.setRunning(false)
}
g5(0.45) {
    let b = cards5["帮我写个请假条"]!, sh = b.impl
    check(openRow("leave", sh), "点开请假条")
    check(hasButton("复制", in: sh.rail.window) && !sh.current.cards["leave"]!.actions.contains { $0.title.hasPrefix("插入到") }, "不在输入框上问的：主按钮「复制」，没有「插入到」")
    check(sh.current.cards["leave"]?.actions.count == 1 && sh.current.cards["leave"]?.actions.first?.style == .primary, "只有一个白底的「复制」")
    snapshotParts(shellParts(sh), "5b_draft_copy")
    NSPasteboard.general.clearContents()
    check(press("复制", in: sh.rail.window) && pasteboard5() == "王经理：我因家中有事，周五请假一天。", "按「复制」：复制的是草稿正文（不是标题）")
    check(visibleTexts(in: sh.rail.window).contains("已复制"), "按钮写「已复制」")
    // 写作类要求、没用草稿卡：结论行「插入到 Mail」
    let c = open5("帮我回一下 Leo：周五可以", target: AgentInsertTarget(app: "Mail", frame: nil), at: CGPoint(x: vis.minX + 460, y: vis.minY + 280))
    c.setMessage("好的，**周五**可以，我下午三点以后都有空。")
    c.setRunning(false)
}
g5(0.4) {
    let c = cards5["帮我回一下 Leo：周五可以"]!, sh = c.impl
    check(!sh.conclusion.insertButton.isHidden && sh.conclusion.insertButton.shownTitle.hasSuffix("插入到 Mail") && !sh.conclusion.copyButton.isHidden,
          "写作类要求、没有草稿卡：结论行「插入到 Mail」在复制旁边（\(sh.conclusion.insertButton.shownTitle)）")
    check(sh.conclusion.insertButton.frame.maxX <= sh.conclusion.copyButton.frame.minX && abs(sh.conclusion.insertButton.frame.midY - sh.conclusion.copyButton.frame.midY) < 0.5,
          "插入在复制左边，同一行")
    snapshotParts(shellParts(sh), "5b_answer_insert")
    check(press("插入到 Mail", in: sh.window), "点结论行的「插入到 Mail」")
    check(inserted5.last == "好的，周五可以，我下午三点以后都有空。", "插的是整段回答（去掉了 Markdown 记号）（\(inserted5.last ?? "-")）")
}
g5(0.3) {
    let c = cards5["帮我回一下 Leo：周五可以"]!, sh = c.impl
    check(sh.conclusion.insertLook == .inserted("已插入到 Mail") && !sh.conclusion.undoButton.isHidden, "结论行：「✓ 已插入到 Mail」+「撤销」")
    snapshotParts(shellParts(sh), "5b_answer_inserted")
    let n = undone5
    check(press("撤销", in: sh.window), "点结论行的「撤销」")
    check(undone5 == n + 1, "撤销交给调用方")
}
g5(0.3) {
    let c = cards5["帮我回一下 Leo：周五可以"]!, sh = c.impl
    check(sh.conclusion.insertLook == .ready("插入到 Mail") && sh.conclusion.undoButton.isHidden, "撤销了：回到「插入到 Mail」")
    // 不是写作类要求：没有
    let d = open5("这封邮件讲了什么", target: AgentInsertTarget(app: "Mail", frame: nil), at: CGPoint(x: vis.minX + 500, y: vis.minY + 300))
    d.setMessage("讲的是周三晚上的设计分享会。")
    d.setRunning(false)
}
g5(0.35) {
    let d = cards5["这封邮件讲了什么"]!, sh = d.impl
    check(sh.conclusion.insertButton.isHidden && sh.conclusion.insertLook == nil, "不是写作类要求：结论行没有插入")
    // 「接着问 · 带上了 …」：长的窗口标题折成 2 行
    d.appendUser("那我要不要带电脑")
    d.setRunning(true)
    d.markContinued(AgentRoundVia(label: "拿不准 · 先接着问", place: "Safari「一个特别特别长的网页标题：Swift 并发入门、actor 隔离和 Sendable 检查的那些坑」", tone: .unsure, bundleID: "com.apple.Safari"))
}
g5(0.35) {
    let d = cards5["这封邮件讲了什么"]!, sh = d.impl
    check(sh.process.viaLines == 2, "长的窗口标题：「接着问 · 带上了 …」折成 2 行（\(sh.process.viaLines)）")
    let row = sh.process.splitButton.convert(sh.process.splitButton.bounds, to: sh.process)
    check(hasButton("改成新对话", in: sh.window) && row.height == 22, "「改成新对话」还在那一行")
    snapshotParts(shellParts(sh), "5b_carried_wrap")
    d.markContinued(AgentRoundVia(label: "接着问", place: "Mail「分享会」", tone: .sure, bundleID: "com.apple.mail"))
}
g5(0.3) {
    let d = cards5["这封邮件讲了什么"]!, sh = d.impl
    check(sh.process.viaLines == 1, "短的还是 1 行")
    // 减弱动态效果：问题胶囊图标的流光停住；变回来马上又转（听通知，不用等重画）
    check(sh.pill.icon.ring == .run && (AgentShellStyle.reduceMotion || sh.pill.icon.ringSpinning), "运行中：问题胶囊图标外圈流光在转")
    let was = AIMotion.reduceMotionOverride
    AIMotion.reduceMotionOverride = true
    check(!sh.pill.icon.ringSpinning, "减弱动态效果：流光马上停住（静止的彩虹描边）")
    AIMotion.reduceMotionOverride = false
    check(sh.pill.icon.ringSpinning, "关掉减弱动态效果：马上又转起来")
    AIMotion.reduceMotionOverride = was
    check(AIMotion.appear == 0.44 && AIMotion.stagger == 0.045 && AIMotion.resize == 0.34 && AIMotion.collapse == 0.2 && AIMotion.shimmerPeriod == 3.2 && AIMotion.amberBreath == 1.5,
          "节奏表：块出现 440ms / 错开 45ms、高度 340ms、收拢 200ms、流光 3.2 秒、琥珀 1.5 秒")
    d.setRunning(false)
    for c in cards5.values { c.close() }
}
g5(0.5) {
    check(!panel.hasVisibleCard, "5b：都关掉了")
}

// ================= 6r：真的鼠标 / 键盘点一遍 + 开合动效 + 能按的都按完了 / 忽略 =================
// 无障碍「按下」和离屏截图都发现不了「盖在上面的一层把点击吞了」「动画悄悄没加上」这类毛病：这里用真的 NSEvent 点、按键，
// 每个看得见的能点的控件都用 hitTest 查一遍真的点得到；开合、翻页查动画真的挂上了
var flow6: [FlowStep] = []
func g6(_ d: TimeInterval, _ b: @escaping () -> Void) { flow6.append(.pause(d, b)) }
func w6(_ what: String, _ timeout: TimeInterval = 4, _ cond: @escaping () -> Bool) { flow6.append(.wait(what, timeout, cond)) }
var card6: AgentCard!
var sh6: AgentCardShell { card6.impl }
var follow6: [String] = []
var sent6: [String] = []
var holds6: [Bool] = []
func st6r(_ id: String) -> AICardState? { sh6.current.states[id] }
/// 真的鼠标点一下（窗口坐标）：松开先排进队列，再送按下（按下里有跟踪循环的控件会取到这次松开；按住说话的输入框先压着按下，松开时放回去）
func realClick(_ w: NSWindow, _ p: NSPoint) {
    let mk = { (t: NSEvent.EventType) in NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
    NSApp.postEvent(mk(.leftMouseUp), atStart: false)
    NSApp.sendEvent(mk(.leftMouseDown))
}
func realClick(_ v: NSView) {
    guard let w = v.window else { check(false, "要点的控件不在窗口里"); return }
    realClick(w, v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil))
}
/// 只送一个鼠标事件（按住说话：按下、等一会儿、松开）
func realMouse(_ type: NSEvent.EventType, _ v: NSView) {
    guard let w = v.window else { return }
    let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
    NSApp.sendEvent(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!)
}
/// 放进事件队列的按键（带修饰键；NSApp.currentEvent 是它）
func postKey(_ w: NSWindow, _ ch: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags) {
    for t in [NSEvent.EventType.keyDown, .keyUp] {
        NSApp.postEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!, atStart: false)
    }
}
func realKey(_ w: NSWindow, _ ch: String, _ code: UInt16) {
    for t in [NSEvent.EventType.keyDown, .keyUp] {
        NSApp.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!)
    }
}
/// 看得见的、能点的：按钮 / 控件、能编辑的文本框、无障碍角色是按钮的
func clickable6(_ v: NSView) -> Bool {
    if v.isHiddenOrHasHiddenAncestor || v.bounds.width < 4 || v.bounds.height < 4 || v.alphaValue < 0.05 || v is AIGhostView { return false }
    if let f = v as? NSTextField { return f.isEditable }
    if v is NSImageView { return v.accessibilityRole() == .button }     // 按钮里的小图标：点击本来就交给外面那个按钮
    if v is NSControl { return true }
    return v.accessibilityRole() == .button
}
/// 每个能点的控件：窗口的 contentView.hitTest(中心点) 落在它自己或它里面（hitTest 吃的是父视图坐标，contentView 的父视图就是窗口坐标）
func hitSweep6(_ what: String) {
    var n = 0
    var bad: [String] = []
    for w in [sh6.window, sh6.rail.window] where w.isVisible {
        guard let root = w.contentView else { continue }
        for v in allViews(root) where clickable6(v) {
            let c = NSPoint(x: v.bounds.midX, y: v.bounds.midY)
            guard v.visibleRect.contains(c) else { continue }      // 滚出去的不算
            n += 1
            let hit = root.hitTest(v.convert(c, to: nil))
            let ok = hit.map { $0 === v || $0.isDescendant(of: v) || (v is NSTextField && $0 is NSTextView) } ?? false
            if !ok { bad.append("\(type(of: v))「\(v.accessibilityLabel() ?? (v as? NSTextField)?.placeholderString ?? "")」→ \(hit.map { String(describing: type(of: $0)) } ?? "nil")") }
        }
    }
    check(n >= 10 && bad.isEmpty, "\(what)：\(n) 个看得见的能点的控件，中心都点得到" + (bad.isEmpty ? "" : "：\(bad.prefix(4))"))
}
func button6(_ label: String, in w: NSWindow) -> NSView? {
    allViews(w.contentView!).first { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityRole() == .button && $0.accessibilityLabel() == label }
}
/// 这个视图或它里面的图层上挂着名字里有 key 的动画
func animating6(_ v: NSView?, _ key: String) -> Bool {
    guard let v else { return false }
    return allViews(v).contains { $0.layer?.animationKeys()?.contains { $0.contains(key) } == true }
}
/// 块里面的几层（玻璃、描边、内容区）也在变大小：不是只有块自己的图层在动（那样里面一下子就是新高度，看着是一跳）
func innerResizing6(_ v: NSView?) -> Bool {
    guard let v else { return false }
    return allViews(v).dropFirst().filter { $0.layer?.animation(forKey: "bounds") != nil }.count >= 3
}
let obj6: (String, String, String) -> String = { id, t, sub in
    "```tapkite\n{\"id\":\"\(id)\",\"type\":\"object\",\"title\":\"\(t)\",\"rows\":[{\"title\":\"\(sub)\",\"sub\":\"查到的\"}]}\n```\n\n"
}
let reply6 = """
理好了：3 件要你拍板，3 张是查到的。

```tapkite
{"id":"mia","type":"choice","title":"回 Mia：转给法务吗","options":[{"title":"转给法务","recommended":true,"actions":[{"title":"转给法务","do":"agent","style":"primary"}]},{"title":"先不转","actions":[{"title":"先不转","do":"local"}]}]}
```

```tapkite
{"id":"todo","type":"list","title":"还没做","note":"要你动手","need":true,"rows":[{"title":"一条路径未覆盖"},{"title":"页面里的「要你定的」「请你手测」","actions":[{"title":"整理","do":"agent","say":"把页面里要你定的整理成卡片"}]}]}
```

```tapkite
{"id":"pick","type":"choice","title":"和 Leo 约评审","options":[{"title":"周二 10:00","sub":"你们都空","recommended":true,"actions":[{"title":"发邀请","do":"agent","style":"primary"}]},{"title":"周三 14:00","sub":"Leo 要从别的会赶过来","actions":[{"title":"发周三的邀请","do":"agent","style":"primary"}]}]}
```

""" + obj6("r1", "日历", "设计分享会 周三 19:30") + obj6("r2", "超预算", "3 项 +14%") + obj6("r3", "航班", "MU5101 周四 08:00")

g6(0.3) {
    log("—— 6r：真的鼠标 / 键盘点一遍、开合动效、能按的都按完了 / 忽略 ——")
    card6 = panel.openAgentCard(question: "这周的事帮我理一下", near: CGPoint(x: vis.midX - 260, y: vis.minY + 100), agentName: "Codex", appBundleID: "com.apple.mail")
    card6.onFollowUp = { follow6.append($0) }
    card6.onCardAction = { sent6.append($0) }
    card6.onEditMessage = { _, _ in }
    card6.setRunning(true)
    card6.setMessage(reply6)
}
g6(0.2) { card6.setRunning(false) }
g6(0.7) {
    let r = sh6.rail
    check(nowRows(sh6) == ["mia", "todo", "pick", "r1", "r2", "r3"] && r.folder.readingID == "mia", "清单：3 件要你拍板在前（第一件自己点开）、3 张结果卡在后（\(nowRows(sh6))）")
    // 1：直接回答（没用工具）的一轮：没有过程块，也没有「没有用到工具 / 直接回答」
    let texts = visibleTexts(in: sh6.window)
    check(sh6.process.superview == nil && !texts.contains("没有用到工具") && !texts.contains("直接回答"), "没用工具的一轮：不要过程块")
    hitSweep6("清单 + 点开的决策卡 + 输入胶囊")
    // 锚 / 钉：真的点
    realClick(sh6.mainBlock.button)
}
g6(0.25) {
    check(sh6.isMain, "真的点锚：设成主会话")
    realClick(sh6.mainBlock.button)
}
g6(0.25) {
    check(!sh6.isMain, "再点一下：取消主会话")
    realClick(sh6.pinBlock.button)
}
g6(0.25) {
    check(sh6.isPinned, "真的点钉：钉住")
    realClick(sh6.pinBlock.button)
}
g6(0.25) {
    check(!sh6.isPinned, "再点一下：取消钉住")
    // 输入框：真的点进去、打两个字、回车
    realClick(sh6.capsule.field)
}
g6(0.35) {
    let f = sh6.capsule.field
    check(sh6.capsule.isEditingText, "真的点输入框：开始打字（第一响应者是它的编辑器）")
    keyCheck(f.window?.isKeyWindow == true, "真的点输入框：窗口成为 key（keyWindow \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil")）")
    if let w = f.window { realKey(w, "a", 0); realKey(w, "b", 11) }
}
g6(0.25) {
    let f = sh6.capsule.field
    check(f.stringValue == "ab", "真的按键：输入框里是「ab」（\(f.stringValue)）")
    // ⇧回车换行（走事件队列：NSApp.currentEvent 才是这次按键）
    if let w = f.window { postKey(w, "\r", 36, .shift); postKey(w, "c", 8, []) }
}
g6(0.3) {
    let f = sh6.capsule.field
    check(f.stringValue == "ab\nc" && follow6.isEmpty, "⇧回车：换行，不发出去（\(f.stringValue.debugDescription)）")
    if let w = f.window { realKey(w, "\r", 36) }
}
g6(0.3) {
    check(follow6 == ["ab\nc"], "回车：onFollowUp 收到「ab⏎c」（\(follow6)）")
    // 按住输入框不动 = 按住说话（鼠标 / 触控板）
    holds6 = []
    card6.onFollowUpVoiceHold = { holds6.append($0) }
    realMouse(.leftMouseDown, sh6.capsule.field)
}
g6(0.65) {
    check(holds6 == [true], "按住输入框 0.45 秒：开始按住说话（\(holds6)）")
    realMouse(.leftMouseUp, sh6.capsule.field)
}
g6(0.2) {
    check(holds6 == [true, false], "松开：结束（\(holds6)）")
    card6.onFollowUpVoiceHold = nil
    // 清单：真的点一行 → 换读那张；再点一下收起
    realClick(allViews(folderRow("r2", sh6)!).first { $0.accessibilityRole() == .button }!)
}
g6(0.5) {
    check(sh6.rail.folder.readingID == "r2" && sh6.rail.view(for: "r2")?.superview != nil && st6r("r2")?.isUnseen == false, "真的点清单里的一行：换读那张（在读 \(sh6.rail.folder.readingID ?? "-")）")
    realClick(allViews(folderRow("r2", sh6)!).first { $0.accessibilityRole() == .button }!)
}
g6(0.5) {
    // 收起以后，等你拍板的又自己点开（没关过它）
    check(sh6.rail.folder.readingID == "mia", "再点一下正读的那行：收起，等你拍板的那张又自己点开（在读 \(sh6.rail.folder.readingID ?? "-")）")
    hitSweep6("清单 + 正读的决策卡")
    // 「忽略」：马上走、什么都不发
    if let b = button6("忽略「回 Mia：转给法务吗」", in: sh6.rail.window) { realClick(b) } else { check(false, "找到标题那行的「忽略」") }
}
g6(0.4) {
    let r = sh6.rail
    check(st6r("mia")?.ignored == true && place("mia", sh6) == .closed && !nowRows(sh6).contains("mia") && sent6.isEmpty, "点「忽略」：马上离开「现状」、什么都没发（\(nowRows(sh6))）")
    check(folderRow("mia", sh6)?.gistText.contains("忽略了") == true, "进「已完成 · 你关掉的」：一行「忽略了」（\(folderRow("mia", sh6)?.gistText ?? "-")）")
    showTab(.now, sh6)
    check(sh6.undecidedCount == 2 && r.folder.readingID == "todo", "不再算等你：还剩 2 件（\(sh6.undecidedCount)），自己换到下一张（\(r.folder.readingID ?? "-")）")
}
g6(0.4) {
    // 「还没做」：一行没按钮，一行的按钮交回 Agent —— 真的点「整理」
    if let b = button6("整理", in: sh6.rail.window) { realClick(b) } else { check(false, "找到「还没做」上的「整理」") }
}
g6(0.2) {
    check(sent6.count == 1 && sent6[0].contains("todo#r1:0"), "「整理」交回 Agent（\(sent6.first?.prefix(40) ?? "-")）")
    check(sh6.rounds.count == 2, "没在跑时点的：另开一轮")
    card6.setMessage("整理好了。\n```tapkite\n{\"op\":\"status\",\"id\":\"todo#r1:0\",\"ok\":true,\"line\":\"已读完页面，整理成两张卡\"}\n```")
    card6.setRunning(false)
}
g6(0.15) {
    // A：能拍板的按钮都按完了 → 算拍过板：不再算等你，停一下（0.4 秒）再离开「现状」
    check(st6r("todo")?.done == ["r1:0"] && st6r("todo")?.usedAt != nil, "「还没做」能按的都按完了：算拍过板")
    check(sh6.undecidedCount == 1, "只剩 1 件等你（\(sh6.undecidedCount)）")
}
g6(0.7) {
    let r = sh6.rail
    check(place("todo", sh6) == .decided && r.folder.readingID == "pick" && nowRows(sh6).first == "pick", "「还没做」挪到「已完成 · 你拍板的」；换到最后一张等你的（\(nowRows(sh6))）")
    check(r.view(for: "pick")?.ignorable == true && button6("忽略「和 Leo 约评审」", in: r.window) != nil, "决策卡：标题那行有小「忽略」")
    hitSweep6("清单 + 换过来的决策卡")
    // 选项：点开另一个
    if let o = button6("周三 14:00", in: r.window) { realClick(o) } else { check(false, "找到选项「周三 14:00」") }
}
g6(0.05) {
    let v = sh6.rail.view(for: "pick")
    // 两个选项一样高时整张卡不变高：看选项自己的底色在长高变矮
    let grow = v.map { allViews($0).dropFirst().contains { $0.layer?.animation(forKey: "bounds") != nil && $0.accessibilityRole() != .button } } ?? false
    check(st6r("pick")?.selected == 1 && grow && animating6(v, "openFade") && animating6(v, "chevronFlip"),
          "点开另一个选项：选项的底色长高 / 变矮、按钮淡入、箭头转（长高 \(grow)，淡入 \(animating6(v, "openFade"))，箭头 \(animating6(v, "chevronFlip"))）")
}
g6(0.5) {
    if let b = button6("忽略「和 Leo 约评审」", in: sh6.rail.window) { realClick(b) } else { check(false, "找到「忽略「和 Leo 约评审」」") }
}
g6(0.5) {
    check(st6r("pick")?.ignored == true && place("pick", sh6) == .closed && sh6.undecidedCount == 0 && sent6.count == 1 && sh6.rail.folder.readingID == nil,
          "点小「忽略」：不拍板、进「你关掉的」、什么都没发、没有等你的了、阅读区收起")
    let h = card6.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("mia「回 Mia：转给法务吗」：用户点了忽略") && h.contains("pick「和 Leo 约评审」：用户点了忽略"), "下一轮账本：告诉 Agent 两张都忽略了")
    check(h.contains("todo「还没做」：点了「整理」"), "账本：「还没做」点了整理（\(h.prefix(120))…）")
    // 1：接进来的一轮（直接回答）：过程块只剩「接着问 · 带上了 …」一行
    card6.appendUser("那周三晚上我还有空吗")
    card6.setRunning(true)
    card6.markContinued(AgentRoundVia(label: "接着问", place: "Mail「分享会」", tone: .sure, bundleID: "com.apple.mail"))
}
g6(0.3) {
    check(sh6.process.superview != nil && sh6.process.currentTitle == "正在思考…", "在跑：过程块照旧（正在思考…）")
    card6.setMessage("周三 19:30 以后都空着。")
    card6.setRunning(false)
}
g6(0.45) {
    let texts = visibleTexts(in: sh6.window)
    check(sh6.process.superview != nil && sh6.process.viaLine == "接着问 · 带上了 Mail「分享会」的内容" && !texts.contains("没有用到工具"),
          "接进来的一轮（没用工具）：只剩「接着问 · 带上了 …」那一行")
    check(sh6.process.frame.height < 56 && hasButton("改成新对话", in: sh6.window), "薄薄一条（\(Int(sh6.process.frame.height))pt），「改成新对话」还在")
    // 往前 N 轮：真的点开 —— 高度带着玻璃一起动
    if let h = button6("往前 2 轮", in: sh6.window) { realClick(h) } else { check(false, "找到「往前 2 轮」（「整理」自己开过一轮）") }
}
g6(0.05) {
    let hb = sh6.history
    check(hb.open && hb.layer?.animation(forKey: "bounds") != nil && innerResizing6(hb), "点开「往前 2 轮」：高度带着玻璃一起动")
    check(animating6(hb, "openFade") && animating6(hb, "chevronFlip"), "那几轮淡入、箭头转半圈")
}
g6(0.5) {
    if let r = button6("这周的事帮我理一下", in: sh6.window) { realClick(r) } else { check(false, "找到上一轮那一行") }
}
g6(0.05) {
    let hb = sh6.history
    check(hb.expanded == 0 && hb.layer?.animation(forKey: "bounds") != nil && animating6(hb, "openFade"), "点开上一轮：高度动、内容淡入")
    check(!visibleTexts(in: sh6.window).contains("没有用到工具"), "上一轮没用工具：不写「没有用到工具」")
}
g6(0.5) {
    hitSweep6("往前 2 轮展开 + 接进来的一轮")
    card6.close()
}
g6(0.5) {
    check(!panel.hasVisibleCard, "6r：关掉了")
    // 旧排法才有的：一摞的头、翻页、标题那行收起 / 展开
    inOldRail = true
    sent6 = []
    follow6 = []
    card6 = oldRail { panel.openAgentCard(question: "这周的事帮我理一下", near: CGPoint(x: vis.midX - 260, y: vis.minY + 100), agentName: "Codex", appBundleID: "com.apple.mail") }
    card6.onCardAction = { sent6.append($0) }
    card6.setRunning(true)
    card6.setMessage(reply6)
}
g6(0.2) { card6.setRunning(false) }
g6(0.7) {
    let r = sh6.rail
    check(r.deckPile.superview != nil && sh6.current.deckQueue == ["mia", "todo", "pick"] && r.pile.superview != nil,
          "3 件要你拍板叠成一摞、3 张结果卡摞起（\(sh6.current.deckQueue)）")
    hitSweep6("一摞 + 摞起 + 输入胶囊")
    check(r.deckHeader.ignoreButton.superview != nil && hasButton("忽略", in: r.window) && hasButton("稍后", in: r.window), "一摞的头：「稍后」旁边有「忽略」")
    // 摞起：真的点 ›
    realClick(sh6.rail.pileHeader.nextTap)
}
g6(0.06) {
    let p = sh6.rail.pile
    check(sh6.current.pileTop == "r2" && p.card === sh6.rail.view(for: "r2"), "真的点 ›：翻到第 2 张（\(sh6.current.pileTop ?? "-")）")
    check(p.isFlipping, "新的那张从扇形里升上来（卡片上挂着翻页动画）")
    check(p.card?.contentView.subviews.contains { $0.layer?.animation(forKey: "pileFlip") != nil } == true, "新的那张的内容在淡进来（动画真的挂上了）")
}
g6(0.7) {
    check(!sh6.rail.pile.isFlipping && sh6.rail.pile.subviews.allSatisfy { !($0 is AIGhostView) }, "翻完：动画走完、旧的那张的影子拿掉了")
    // 一摞的「忽略」：最上面那张马上走，不等 5 秒、什么都不发
    if let b = button6("忽略", in: sh6.rail.window) { realClick(b) } else { check(false, "找到一摞头上的「忽略」") }
}
g6(0.2) {
    let r = sh6.rail
    check(st6r("mia")?.ignored == true && sh6.current.deckQueue == ["todo", "pick"] && sent6.isEmpty, "点「忽略」：马上离开一摞、什么都没发（\(sh6.current.deckQueue)）")
    check(r.usedOrder.contains("mia") && visibleTexts(in: r.window).contains("忽略了"), "进「用过的」：一行「忽略了」")
    check(sh6.undecidedCount == 2 && visibleTexts(in: r.window).contains("要你拍板 1 / 2"), "不再算等你：还剩 2 件（\(sh6.undecidedCount)）")
    // 「还没做」：一行没按钮，一行的按钮交回 Agent —— 真的点「整理」
    if let b = button6("整理", in: r.window) { realClick(b) } else { check(false, "找到「还没做」上的「整理」") }
}
g6(0.2) {
    check(sent6.count == 1 && sent6[0].contains("todo#r1:0"), "「整理」交回 Agent（\(sent6.first?.prefix(40) ?? "-")）")
    card6.setMessage("整理好了。\n```tapkite\n{\"op\":\"status\",\"id\":\"todo#r1:0\",\"ok\":true,\"line\":\"已读完页面，整理成两张卡\"}\n```")
}
g6(0.15) {
    // A：能拍板的按钮都按完了 → 算拍过板：不再算等你，停一下（0.4 秒）再离开一摞
    check(st6r("todo")?.done == ["r1:0"] && st6r("todo")?.usedAt != nil, "「还没做」能按的都按完了：算拍过板")
    check(sh6.undecidedCount == 1 && visibleTexts(in: sh6.rail.window).contains("1 件等你"), "栏头：只剩 1 件等你（\(sh6.undecidedCount)）")
}
g6(0.6) {
    let r = sh6.rail
    check(!sh6.current.deckQueue.contains("todo") && r.usedOrder.contains("todo") && r.deckPile.superview == nil,
          "「还没做」离开一摞、进「用过的」；只剩一张：照常展开（\(sh6.current.deckQueue)）")
    check(r.view(for: "pick")?.ignorable == true && button6("忽略「和 Leo 约评审」", in: r.window) != nil, "只剩一张的决策卡：标题那行有小「忽略」")
    hitSweep6("单张决策卡 + 用过的")
    // 卡片栏：真的点标题那行收起 —— 高度带着玻璃一起动、下面的块跟着挪、内容淡出、箭头转
    if let h = button6("收起「和 Leo 约评审」", in: r.window) { realClick(h) } else { check(false, "找到「收起「和 Leo 约评审」」") }
}
g6(0.05) {
    let r = sh6.rail
    let v = r.view(for: "pick")
    check(st6r("pick")?.collapsed == true, "真的点标题那行：收起")
    check(v?.layer?.animation(forKey: "bounds") != nil && innerResizing6(v), "收起：卡片和里面的玻璃一起变矮（340ms，不是一跳）")
    check(animating6(v, "closeFade") && animating6(v, "chevronFlip"), "收起：内容原处淡出、箭头转半圈")
    let below = r.outerBlocks.drop { $0 !== v }.dropFirst().first
    check(below?.layer?.animation(forKey: "position") != nil, "下面那块跟着挪上来")
}
g6(0.5) {
    if let h = button6("展开「和 Leo 约评审」", in: sh6.rail.window) { realClick(h) } else { check(false, "找到「展开「和 Leo 约评审」」") }
}
g6(0.05) {
    let v = sh6.rail.view(for: "pick")
    check(st6r("pick")?.collapsed == false && v?.layer?.animation(forKey: "bounds") != nil && animating6(v, "openFade"), "展开：高度动、内容淡入")
}
g6(0.5) {
    // 选项：点开另一个
    if let o = button6("周三 14:00", in: sh6.rail.window) { realClick(o) } else { check(false, "找到选项「周三 14:00」") }
}
g6(0.05) {
    let v = sh6.rail.view(for: "pick")
    // 两个选项一样高时整张卡不变高：看选项自己的底色在长高变矮
    let grow = v.map { allViews($0).dropFirst().contains { $0.layer?.animation(forKey: "bounds") != nil && $0.accessibilityRole() != .button } } ?? false
    check(st6r("pick")?.selected == 1 && grow && animating6(v, "openFade") && animating6(v, "chevronFlip"),
          "点开另一个选项：选项的底色长高 / 变矮、按钮淡入、箭头转（长高 \(grow)，淡入 \(animating6(v, "openFade"))，箭头 \(animating6(v, "chevronFlip"))）")
}
g6(0.5) {
    // 只剩一张的「忽略」
    if let b = button6("忽略「和 Leo 约评审」", in: sh6.rail.window) { realClick(b) } else { check(false, "找到「忽略「和 Leo 约评审」」") }
}
g6(0.3) {
    check(st6r("pick")?.ignored == true && sh6.rail.usedOrder.contains("pick") && sh6.undecidedCount == 0 && sent6.count == 1,
          "点小「忽略」：不拍板、进「用过的」、什么都没发、没有等你的了")
    let h = card6.hiddenContext(includeLedger: true) ?? ""
    check(h.contains("mia「回 Mia：转给法务吗」：用户点了忽略") && h.contains("pick「和 Leo 约评审」：用户点了忽略"), "下一轮账本：告诉 Agent 两张都忽略了")
    check(h.contains("todo「还没做」：点了「整理」"), "账本：「还没做」点了整理（\(h.prefix(120))…）")
    card6.close()
    inOldRail = false
}
g6(0.5) { check(!panel.hasVisibleCard, "6r 旧排法那张也关掉了") }

// ================= 后台接着办（RecordDriver）：只凭记录显示的地方（设置里的日报 / 周报）让那份对话在后台办一轮 =================
// host（会话、对话记录、后端）是脚本扮演的 RDHost：按记录重开 = 真的 openAgentCard(restoring:) + AgentCard.replay，接上会话 = 设 onFollowUp / onCardAction
// （Coordinator.bind 设的那两样），Agent 的回答脚本给；driver、外壳、胶囊架、飞行都是真的。
// ① 没开着、页面上点了「采用」→ 不经过手边，右上角直接一个圆点（先藏着，从按钮那块飞过去、落地才露出来；起点 / 终点 / 时长），在转、activity 在办、发了通知；
//    接上会话 → 卡上那个按钮在办、发了【卡片操作】、新的一轮、不弹出来；Agent 报一步 → activity 的这一步跟着换、又发一次通知；
//    回报 + 做完 → 照收着的规矩原地展开精简卡、activity 停下
// ② 已经开着：收着的（就在它上面发、不另开、飞进它的圆点）、在手边在跑的（插话、不收走、飞到问题胶囊）、展开着的（还展开着、选了哪个）、
//    归档着的（放回胶囊架收着、不展开、圆点落地才露出来）；刚重开还在接回时再发 → 不接（稍后再试）
// ③ 接回失败：会话都接不上 → 卡上一行出错、什么都没发、当成刚做完没看（原地展开精简卡）；原来的会话接不回、新开带前情 → 照样发出去、第一句带前情
// ④ 不接的几种：记录不在了、「保存语音与对话记录」关着、按钮已经办过了（照记录重放查）、空的一句 —— 都不开卡
// ⑤ 等你确认权限：activity 的 needsUser、圆点琥珀；拒了接着跑、needsUser 回去
// ⑥ 减弱动态效果：不飞（lastFlight 是 nil），圆点直接出现
// ⑦ 更正卡重开后还在：真的外壳里一轮进行中点了「好」、Agent 回报（不带按钮 key）又更新 → 更正卡；存下记录、关掉、按记录重开 → 更正卡还在、
//    卡片栏（含「用过的」）和关掉前一样、和只凭记录取的一样；升级前的旧记录（没记更正卡）也一样
var flowR: [FlowStep] = []
func gR(_ d: TimeInterval, _ b: @escaping () -> Void) { flowR.append(.pause(d, b)) }
func wR(_ what: String, _ timeout: TimeInterval = 4, _ cond: @escaping () -> Bool) { flowR.append(.wait(what, timeout, cond)) }

final class RDHost: RecordDriverHost {
    struct Rec { var question: String; var turns: [AgentReplayTurn]; var states: [String: AICardStateRecord] = [:] }
    enum Connect { case resume, fresh, fail }
    var records: [UUID: Rec] = [:]
    var keepHistory = true
    var backendReady = true
    var connect = Connect.resume
    var delay: TimeInterval = 0.3
    /// Agent 收到的（哪份记录、发过去的话）
    var sent: [(record: UUID, text: String)] = []
    var revealed: [UUID] = []
    var cards: [UUID: AgentCard] = [:]

    func lookup(_ id: UUID) -> RecordLookup {
        guard let r = records[id] else { return RecordLookup(exists: false, keepHistory: keepHistory, backendReady: backendReady) }
        return RecordLookup(exists: true, keepHistory: keepHistory, backendReady: backendReady,
                            turns: r.turns.map { AICardReplay.Turn(user: $0.user, text: $0.text) }, states: r.states)
    }

    func reopenOnShelf(_ id: UUID, hidden: Bool, draft: RecordDraft?, then: @escaping (AgentCardShell) -> Void) -> AgentCardShell? {
        guard let r = records[id], !panel.shelf.convs.contains(where: { !$0.isClosing && $0.conversationKey == id.uuidString }) else { return nil }
        let card = panel.openAgentCard(question: r.question, near: .zero, agentName: "Codex", restoring: (archived: false, main: false), hidden: hidden)
        card.conversationKey = id.uuidString
        card.replay(r.turns, states: r.states)
        card.onClose = { draft?.cancel("对话已关闭") }
        card.setRunning(true)
        cards[id] = card
        let how = connect
        later(delay) { [weak self] in
            guard let self, !card.isClosed else { return }
            if how == .fail {
                draft?.cancel("连不上 AI 助手")
                card.showError("连不上 AI 助手")
                card.setRunning(false)
                card.finishRestore(as: AgentShelfArrival.running.afterFailure)
                return
            }
            self.bind(card, id, primer: how == .fresh ? "下面是你和用户之前的一段对话（用户从记录里打开，接着聊）：…" : nil)
            card.setRunning(false)
            card.finishRestore(as: .running)
            then(card.impl)
        }
        return card.impl
    }

    func reveal(_ id: UUID) { revealed.append(id) }

    func sendRecordText(_ text: String, to record: UUID, on shell: AgentCardShell) -> Bool {
        guard cards[record]?.impl === shell, let send = shell.onFollowUp else { return false }
        shell.acknowledgeOutstanding()
        send(text)
        return true
    }

    /// 后端插得进话
    var steers = true
    /// 自动任务发回来的（哪份记录、开头那一行、是不是插话）
    var events: [(record: UUID, question: String, interject: Bool)] = []

    func recordSteers(_ record: UUID, on shell: AgentCardShell) -> Bool { steers }

    func sendRecordEvent(_ event: RecordEvent, to record: UUID, on shell: AgentCardShell, interject: Bool) -> Bool {
        guard let card = cards[record], card.impl === shell, shell.onFollowUp != nil else { return false }
        if card.isRunning {
            guard interject, steers else { return false }
            card.interject(event.question, steering: true)
        } else {
            guard !interject else { return false }
            card.beginAgentRound(event.question)
            card.setRunning(true)
        }
        events.append((record, event.question, interject))
        sent.append((record, event.prompt))
        return true
    }

    /// 接上会话（Coordinator.bind 设的那两样，简化）：话 → 没在跑开新一轮、在跑是插话；按钮的隐藏消息 → 没在跑就开始跑。primer：第一句前面带的前情
    func bind(_ card: AgentCard, _ id: UUID, primer: String? = nil) {
        var primer = primer
        func out(_ s: String) -> String { defer { primer = nil }; return [primer, s].compactMap { $0 }.joined(separator: "\n\n") }
        card.onFollowUp = { [weak self, weak card] text in
            guard let self, let card else { return }
            if card.isRunning { card.interject(text, steering: true) } else { card.appendUser(text) }
            card.setRunning(true)
            self.sent.append((id, out(text)))
        }
        card.onCardAction = { [weak self, weak card] msg in
            guard let self, let card else { return }
            _ = card.takeActionRoundQuestion()
            self.sent.append((id, out(msg)))
            if !card.isRunning { card.setRunning(true) }
        }
        cards[id] = card
    }
}

let rd = RDHost()
let rdDriver = RecordDriver(host: rd, panel: panel)
var rdPosts: [UUID] = []
_ = NotificationCenter.default.addObserver(forName: RecordConversations.activityChanged, object: nil, queue: nil) { n in
    if let id = n.userInfo?[RecordConversations.recordKey] as? UUID { rdPosts.append(id) }
}
func rdID(_ n: Int) -> UUID { UUID(uuidString: String(format: "5EC0BD00-0000-4000-8000-%012d", n))! }
let rdA = rdID(1), rdB = rdID(2), rdC = rdID(3), rdD = rdID(4), rdE = rdID(5), rdF = rdID(6), rdG = rdID(7), rdH = rdID(8), rdK = rdID(9), rdW = rdID(10)
let rdSkill = #"{"id":"skill","type":"confirm","title":"把这条做法记成习惯？","actions":[{"title":"采用","do":"agent","style":"primary","busy":"记着…"},{"title":"先不要","do":"agent"}]}"#
let rdSlot = #"{"id":"slot","type":"choice","title":"周会挪到哪天","options":[{"title":"周二","actions":[{"title":"就这天","do":"agent"}]},{"title":"周四","actions":[{"title":"就这天","do":"agent"}]}]}"#
func rdRec(_ q: String, _ cards: [String], states: [String: AICardStateRecord] = [:]) -> RDHost.Rec {
    RDHost.Rec(question: q, turns: [AgentReplayTurn(user: true, text: q), AgentReplayTurn(user: false, text: "理好了。" + block("[" + cards.joined(separator: ",") + "]"))],
               states: states)
}
func rdCard(_ json: String) -> AICard {
    guard case .put(let c)? = AICardProtocol.parseBlock(json).first else { fatalError("没解析出卡片") }
    return c
}
func rdReq(_ id: UUID, _ json: String, _ key: String) -> AICardAgentRequest {
    let c = rdCard(json)
    return AICardAgentRequest(conversation: id.uuidString, card: c, key: key, action: c.action(for: key)!)
}
let rdImage = NSImage(size: NSSize(width: 120, height: 32), flipped: false) { r in
    NSColor.systemBlue.setFill()
    NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
    return true
}
/// 页面上点的那块（CG）和它的截图
var rdOrigin: RecordSendOrigin { RecordSendOrigin(rect: CGRect(x: vis.minX + 420, y: vis.minY + 380, width: 120, height: 32), image: rdImage) }
func rdPostCount(_ id: UUID) -> Int { rdPosts.filter { $0 == id }.count }
func eq(_ r: RecordSendResult, _ want: RecordSendResult, _ what: String) { check(r == want, what + "（\(r)）") }
func rdShell(_ id: UUID) -> AgentCardShell? { rdDriver.openShell(id) }
var rdN = 0
/// 一张开着的、接上了会话的卡（像这份记录早就开着），在手边
func rdOpen(_ id: UUID, _ q: String, cards: [String], at p: CGPoint) -> AgentCard {
    rd.records[id] = rdRec(q, cards)
    let c = panel.openAgentCard(question: q, near: p, agentName: "Codex")
    c.conversationKey = id.uuidString
    c.setRunning(true)
    c.setMessage("理好了。" + block("[" + cards.joined(separator: ",") + "]"))
    c.setRunning(false)
    rd.bind(c, id)
    return c
}

gR(0.3) {
    log("—— 后台接着办（RecordDriver）——")
    shelf.enabled = true
    clockOffset = 0
    AgentShelf.now = { CACurrentMediaTime() + clockOffset }
    shelf.timing = AgentShelfTiming()
    shelf.timing.quickReply = 3600
    AgentShellStyle.reduceMotionOverride = false
    for c in shelf.convs { c.close(animated: false) }
    rdDriver.watch()
}
// ① 没开着、页面上点了「采用」
gR(0.4) {
    rd.records[rdA] = rdRec("这周的事帮我理一下", [rdSkill, rdSlot])
    let n0 = shelf.convs.count, p0 = rdPostCount(rdA)
    let r = rdDriver.send(.action(rdReq(rdA, rdSkill, "a0")), to: rdA, from: rdOrigin)
    check(r == .accepted, "① 没开着、页面上点了「采用」：接了（\(r)）")
    guard let s = rdShell(rdA) else { check(false, "① 按记录重开了一张"); return }
    check(shelf.convs.count == n0 + 1 && s.dock == .shelf && !s.window.isVisible && s.restoring, "不经过手边：直接收在胶囊架上，窗口没出来")
    let it = shelf.item(for: s)
    check(it != nil && (it?.alphaValue ?? 1) < 0.05, "圆点已经排好、先藏着（等飞过去落地）")
    if let f = rdDriver.lastFlight, let it, let strip = shelf.strip(for: s) {
        // 胶囊架和发起处在同一块屏幕：从按钮那块（截图）飞；不在同一块（主屏换了）：从胶囊架那块屏幕上飞一个圆点
        let same = ScreenGeometry.screen(containing: mid4(rdOrigin.rect)).map(ScreenGeometry.visibleFrameCG) == ScreenGeometry.visibleFrameCG(AgentShelf.screen(display: strip.display))
        check(f.to == strip.rectCG(of: it) && abs(f.duration - AIMotion.flightLong) < 0.001 && f.arc
              && (same ? f.from == rdOrigin.rect && f.screenshot : !f.screenshot && f.from.width == RecordFlight.dot),
              "飞行：从按钮那块\(same ? "（截图）" : "所在方向（另一块屏幕）")沿弧线飞进它的圆点（\(f)）")
    } else { check(false, "算出了飞行") }
    check(s.animBusy, "飞的这一会儿算「正在飞」（这期间不从藏着的圆点展开）")
    let a = rdDriver.activity(of: rdA)
    check(a?.running == true && a?.needsUser == false && a?.step != nil, "activity：在办（接回会话这一会儿也算）\(String(describing: a))")
    check(rdPostCount(rdA) > p0, "情况变了：发了通知")
    check(rd.sent.isEmpty, "会话还没接上：什么都没发")
}
gR(0.45) {
    guard let s = rdShell(rdA) else { check(false, "① 卡还在"); return }
    check(!s.restoring && s.running, "接上会话：在跑")
    check(rd.sent.last?.record == rdA && rd.sent.last?.text.hasPrefix("【卡片操作】") == true && rd.sent.last?.text.contains("采用") == true,
          "发了和在对话卡片里点「采用」一样的隐藏消息（\(rd.sent.last?.text.prefix(40) ?? "")）")
    check(s.rounds.count == 2 && s.current.question.contains("采用"), "没在跑时点按钮：新的一轮「在卡片「…」上点了「采用」」")
    check(s.current.states["skill"]?.busy == ["a0"] && s.handoffs.values.contains { $0.cardId == "skill" }, "卡上的「采用」在办、等回报（没回报会自动重试）")
    check(shelf.item(for: s)?.ring.ring == .run, "圆点：彩虹在转")
    check(shelf.expanded == nil && !s.window.isVisible && s.dock == .shelf, "不弹出来、不抢焦点")
}
wR("① 落地：圆点露出来") { rdShell(rdA).map { !$0.animBusy && (shelf.item(for: $0)?.alphaValue ?? 0) > 0.9 } ?? false }
gR(0.2) {
    rdN = rdPostCount(rdA)
    rd.cards[rdA]?.upsertTool(id: "t1", title: "写进习惯清单", kind: .edit, status: "in_progress", detail: nil)
}
gR(0.3) {       // 过程块的标题排一遍才换（下一拍）
    shelf.tick()
    let s = rdShell(rdA)!
    check(rdDriver.activity(of: rdA)?.step == s.shelfStatus().line && s.shelfStatus().line.contains("写进习惯清单"), "activity 的这一步和圆点展开时写的一样：\(s.shelfStatus().line)")
}
gR(1.0) {
    shelf.tick()
    check(rdPostCount(rdA) > rdN, "换了一步：又发了一次通知（一步一发，不超过 1 秒一次）")
    let c = rd.cards[rdA]!
    c.upsertTool(id: "t1", title: "写进习惯清单", kind: .edit, status: "completed", detail: nil)
    c.setMessage("记成习惯了。" + block(#"{"op":"status","id":"skill","ok":true,"line":"记成习惯了"}"#))
    c.setRunning(false)
    shelf.tick()
}
wR("① 做完：原地展开精简卡") { rdShell(rdA).map { $0.dock == .expanded && !$0.animBusy } ?? false }
gR(0.2) {
    let s = rdShell(rdA)!
    check(s.compact && s.current.states["skill"]?.done == ["a0"] && s.current.states["skill"]?.busy.isEmpty == true,
          "做完：照收着的规矩原地展开精简卡；「采用」按回报记成办好了")
    check(rdDriver.activity(of: rdA)?.running == false, "activity：停下了")
    shelf.shelve(s, unpin: false, animated: false)
}
// ② 已经开着：收着的
gR(0.3) {
    let s = rdShell(rdA)!
    let n0 = shelf.convs.count, sent0 = rd.sent.count
    check(s.dock == .shelf, "② 收在右上角")
    let r = rdDriver.send(.text("周会也帮我挪到周四"), to: rdA, from: rdOrigin)
    check(r == .accepted && shelf.convs.count == n0 && rdShell(rdA) === s, "② 收着的：就在它上面发，不另开")
    check(rd.sent.count == sent0 + 1 && rd.sent.last?.text == "周会也帮我挪到周四" && s.current.question == "周会也帮我挪到周四" && s.running,
          "和在输入胶囊里打这句一样：新的一轮、在跑")
    check(s.dock == .shelf && shelf.expanded == nil, "还收着、不弹出来")
    check(rdDriver.lastFlight?.to == shelf.item(for: s).flatMap { it in shelf.strip(for: s)?.rectCG(of: it) }, "飞进它的圆点")
    rd.cards[rdA]?.setMessage("挪好了。")
    rd.cards[rdA]?.setRunning(false)
}
gR(0.3) {
    for c in shelf.convs { c.close(animated: false) }
    // 在手边、在跑的
    let b = rdOpen(rdB, "帮我把会议纪要起个头", cards: [rdSlot], at: CGPoint(x: vis.minX + 360, y: vis.minY + 200))
    b.setRunning(true)
    b.setThought("在写…")
}
gR(0.4) {
    let s = rdShell(rdB)!
    let r = rdDriver.send(.text("顺便提一下周会改期"), to: rdB, from: rdOrigin)
    check(r == .accepted && s.current.interjections.last?.text == "顺便提一下周会改期" && s.rounds.count == 1, "② 在手边、正在跑：照运行中再说一句的规矩当插话（不开新一轮）")
    check(s.dock == .float && s.window.isVisible, "在手边的不收走")
    check(rdDriver.lastFlight.map { abs($0.to.midX - s.pillRectCG.midX) < 1 && abs($0.to.midY - s.pillRectCG.midY) < 1 } == true, "飞到它的问题胶囊")
    rd.cards[rdB]?.setRunning(false)
    shelf.shelve(s, unpin: false, animated: false)
}
gR(0.3) {
    let s = rdShell(rdB)!
    shelf.expand(s, auto: false, animated: false)
}
gR(0.3) {
    let s = rdShell(rdB)!
    check(s.dock == .expanded, "② 右上角展开着")
    let r = rdDriver.send(.action(rdReq(rdB, rdSlot, "o1:0")), to: rdB, from: nil)
    let st = s.rounds.last { $0.states["slot"] != nil }?.states["slot"]
    check(r == .accepted && s.dock == .expanded && st?.picked?.option == 1 && st?.busy == ["o1:0"] && s.running,
          "展开着的：还展开着；选了「周四 · 就这天」、在办")
    check(rdDriver.lastFlight == nil, "没给起点：不飞")
    rd.cards[rdB]?.setRunning(false)
    for c in shelf.convs { c.close(animated: false) }
}
// ② 归档着的
gR(0.3) {
    rd.records[rdC] = rdRec("把下载文件夹理一下", [rdSkill])
    let c = panel.openAgentCard(question: "把下载文件夹理一下", near: .zero, agentName: "Codex", restoring: (archived: true, main: false))
    c.conversationKey = rdC.uuidString
    c.replay(rd.records[rdC]!.turns, states: [:])
    rd.bind(c, rdC)
    c.finishRestore(as: .seen)
    check(c.impl.dock == .archived && shelf.item(for: c.impl) == nil, "② 归档着（胶囊架上没有）")
    let r = rdDriver.send(.text("顺手把安装包也删了"), to: rdC, from: rdOrigin)
    check(r == .accepted && c.impl.dock == .shelf && shelf.expanded == nil && !c.impl.window.isVisible, "归档着的：放回胶囊架收着（不展开、不拿到手边）")
    check(shelf.item(for: c.impl).map { $0.alphaValue < 0.05 } == true && c.impl.running, "圆点先藏着等落地；在跑")
}
wR("② 归档的放回后：圆点落地露出来") { rdShell(rdC).map { (shelf.item(for: $0)?.alphaValue ?? 0) > 0.9 && shelf.item(for: $0)?.ring.ring == .run } ?? false }
// ② 刚重开、还在接回时再发
gR(0.2) {
    rd.cards[rdC]?.setRunning(false)
    for c in shelf.convs { c.close(animated: false) }
    rd.records[rdD] = rdRec("帮我看看这周的日程", [rdSkill])
    rd.delay = 3
    check(rdDriver.send(.text("先看周三"), to: rdD, from: nil) == .accepted, "② 没开着：重开（这次接回要 3 秒）")
    eq(rdDriver.send(.text("再看周四"), to: rdD, from: nil), .refused(RecordDriveRules.connecting), "还在接回时再发：不接，稍后再试")
    rdShell(rdD)?.close(animated: false)
    rd.delay = 0.3
}
// ③ 接回失败
gR(0.3) {
    rd.records[rdE] = rdRec("帮我续订域名", [rdSkill])
    rd.connect = .fail
    let sent0 = rd.sent.count
    check(rdDriver.send(.text("续一年"), to: rdE, from: rdOrigin) == .accepted, "③ 接了（会话接不接得上要等一会儿才知道）")
    rdN = sent0
}
gR(0.5) {
    let s = rdShell(rdE)!
    check(!s.current.errors.isEmpty && rd.sent.count == rdN && !s.running, "③ 会话都接不上：卡上一行出错，什么都没发出去")
    shelf.tick()
}
wR("③ 接不上：当成刚做完没看，原地展开精简卡") { rdShell(rdE).map { $0.dock == .expanded && $0.compact && !$0.animBusy } ?? false }
gR(0.2) {
    rd.connect = .fresh
    for c in shelf.convs { c.close(animated: false) }
    rd.records[rdF] = rdRec("帮我约周五的会议室", [rdSkill])
    check(rdDriver.send(.text("下午两点"), to: rdF, from: nil) == .accepted, "③ 原来的会话接不回、新开一个")
}
gR(0.45) {
    check(rd.sent.last?.record == rdF && rd.sent.last?.text.hasPrefix("下面是你和用户之前的一段对话") == true && rd.sent.last?.text.hasSuffix("下午两点") == true,
          "新开的会话：这一句前面带上前情，照样发出去")
    rd.connect = .resume
    rd.cards[rdF]?.setRunning(false)
    for c in shelf.convs { c.close(animated: false) }
}
// ④ 不接的几种
gR(0.3) {
    let n0 = shelf.convs.count
    eq(rdDriver.send(.text("在吗"), to: UUID(), from: rdOrigin), .refused(RecordDriveRules.missing), "④ 记录不在了")
    rd.records[rdG] = rdRec("帮我整理照片", [rdSkill])
    rd.keepHistory = false
    eq(rdDriver.send(.text("按月份分"), to: rdG, from: rdOrigin), .refused(RecordDriveRules.historyOff), "「保存语音与对话记录」关着")
    rd.keepHistory = true
    let used = AICardStateRecord({ let s = AICardState(); s.done = ["a0"]; s.usedAt = Date(); return s }())
    rd.records[rdH] = rdRec("帮我整理照片", [rdSkill], states: ["0/skill": used])
    let r = rdDriver.send(.action(rdReq(rdH, rdSkill, "a0")), to: rdH, from: rdOrigin)
    check(r != .accepted && "\(r)".contains("办过"), "按钮已经办过了（照记录重放查）：\(r)")
    eq(rdDriver.send(.text("   "), to: rdG, from: rdOrigin), .refused(RecordDriveRules.emptyText), "空的一句")
    check(shelf.convs.count == n0 && rdDriver.activity(of: rdG) == nil, "都没开卡、activity 是 nil")
    rdDriver.reveal(rdG)
    check(rd.revealed == [rdG], "reveal 交给 host（Coordinator.openConversation）")
}
// ⑤ 等你确认权限
gR(0.3) {
    rd.records[rdK] = rdRec("把旧的安装包删了", [rdSkill])
    check(rdDriver.send(.text("删吧"), to: rdK, from: nil) == .accepted, "⑤ 发了")
}
gR(0.45) {
    let p0 = rdPostCount(rdK)
    rd.cards[rdK]?.askPermission(title: "删掉 3 个安装包", detail: nil, options: [(id: "allow", name: "允许一次", kind: "allow_once"), (id: "reject", name: "不要", kind: "reject_once")]) { _ in }
    shelf.tick()
    let s = rdShell(rdK)!
    check(rdDriver.activity(of: rdK)?.needsUser == true && s.pill.icon.ring == .wait, "⑤ 等你确认：activity 的 needsUser、图标外圈琥珀")
    check(s.dock == .expanded && s.compact, "没别的展开着：自己展开精简卡找你（要确认的看得见）")
    check(rdPostCount(rdK) > p0, "开始等你：马上发通知")
    rd.cards[rdK]?.declinePermissions()
    shelf.tick()
    check(rdDriver.activity(of: rdK)?.needsUser == false && rdDriver.activity(of: rdK)?.running == true, "确认过了：不再等你，接着跑")
    rd.cards[rdK]?.setRunning(false)
    for c in shelf.convs { c.close(animated: false) }
}
// ⑥ 减弱动态效果
gR(0.3) {
    AgentShellStyle.reduceMotionOverride = true
    rd.records[rdW] = rdRec("帮我看看明天的天气", [rdSkill])
    check(rdDriver.send(.text("要带伞吗"), to: rdW, from: rdOrigin) == .accepted, "⑥ 减弱动态效果：接了")
    check(rdDriver.lastFlight == nil && rdShell(rdW).map { !$0.animBusy } == true, "不飞")
}
gR(0.3) {
    check(rdShell(rdW).flatMap { shelf.item(for: $0) }.map { $0.alphaValue > 0.9 } == true, "圆点直接出现")
    AgentShellStyle.reduceMotionOverride = nil
    for c in shelf.convs { c.close(animated: false) }
}
// ⑦ 更正卡重开后还在
let rdWeekend = { (body: String) in #"{"id":"weekend","type":"confirm","title":"等朋友回消息确认周末的安排","body":""# + body + #"","actions":[{"title":"好","do":"agent","style":"primary"}]}"# }
var rdRail: [String] = [], rdUsed: [String] = [], rdRaw = "", rdRecs: [String: AICardStateRecord] = [:]
func rdRailIDs(_ s: AgentCardShell) -> (rail: [String], used: [String]) {
    let m = s.railModel()
    return (m.top.map(\.id) + (m.deck?.cards.map(\.id) ?? []) + m.results.map(\.id), m.used.map(\.id))
}
gR(0.3) {
    let c = panel.openAgentCard(question: "周末的安排帮我盯着", near: CGPoint(x: vis.minX + 360, y: vis.minY + 200), agentName: "Codex")
    c.conversationKey = rdID(11).uuidString
    rd.bind(c, rdID(11))
    c.setRunning(true)
    c.setMessage("好，盯着。" + block(rdWeekend("回了就提醒你")))
}
gR(0.4) {
    let c = rd.cards[rdID(11)]!, s = c.impl
    // 一轮进行中点了「好」（和真的点一样走 cardAction：交回 Agent、插进这一轮）
    s.cardAction("weekend", key: "a0", action: s.current.cards["weekend"]!.actions[0])
    check(s.current.states["weekend"]?.busy == ["a0"] && rd.sent.last?.text.hasPrefix("【卡片操作】") == true, "⑦ 一轮进行中点了「好」：在办、隐藏消息插进这一轮")
    c.setMessage("已设好提醒。" + block(#"{"op":"status","id":"weekend","ok":true,"line":"已设好提醒"}"#) + block(rdWeekend("朋友回了：周六下午")))
    c.setRunning(false)
}
gR(0.6) {
    let c = rd.cards[rdID(11)]!, s = c.impl
    check(s.current.order == ["weekend", "weekend-fix"] && s.current.states["weekend"]?.stale == true, "拍过板又被更新：旧的过时、追加更正卡 weekend-fix")
    (rdRail, rdUsed) = rdRailIDs(s)
    rdRaw = c.restorableReply
    rdRecs = c.cardStateRecords()
    check(rdRecs["0/weekend"]?.fixedBy == "weekend-fix" && rdRecs["0/weekend"]?.fixedAfter == 1, "记进对话记录：被 weekend-fix 顶掉、在第 1 次 put 之后")
    c.close()
}
gR(0.4) {
    let turns = [AgentReplayTurn(user: true, text: "周末的安排帮我盯着"), AgentReplayTurn(user: false, text: rdRaw)]
    let c = panel.openAgentCard(question: "周末的安排帮我盯着", near: CGPoint(x: vis.minX + 360, y: vis.minY + 200), agentName: "Codex")
    c.replay(turns, states: rdRecs)
    rd.cards[rdID(12)] = c
}
gR(0.5) {
    let s = rd.cards[rdID(12)]!.impl
    let (rail, used) = rdRailIDs(s)
    check(s.current.order == ["weekend", "weekend-fix"] && s.current.alias["weekend"] == "weekend-fix" && s.current.states["weekend"]?.stale == true,
          "⑦ 按记录重开：更正卡还在（以前回来的是标着「已过时」的原来那张、没有更正卡）")
    check(rail == rdRail && used == rdUsed, "卡片栏和关掉前一样：\(rail) / 用过的 \(used)")
    check(s.current.cards["weekend-fix"]?.body == "朋友回了：周六下午" && s.current.cards["weekend"]?.body == "回了就提醒你", "内容也一样：新的在更正卡上")
    let pure = AICardReplay.replay([.init(user: true, text: "周末的安排帮我盯着"), .init(user: false, text: rdRaw)], states: rdRecs)
    check(pure.cards.map(\.id) == rail, "和只凭记录取的一样（设置页看到的）：\(pure.cards.map(\.id))")
    rd.cards[rdID(12)]?.close()
    // 升级前写的旧记录（没记更正卡）
    var old = rdRecs
    if var w = old["0/weekend"] { w.fixedBy = nil; w.fixedAfter = nil; old["0/weekend"] = w }
    let c = panel.openAgentCard(question: "周末的安排帮我盯着", near: CGPoint(x: vis.minX + 360, y: vis.minY + 200), agentName: "Codex")
    c.replay([AgentReplayTurn(user: true, text: "周末的安排帮我盯着"), AgentReplayTurn(user: false, text: rdRaw)], states: old)
    rd.cards[rdID(13)] = c
}
gR(0.5) {
    let s = rd.cards[rdID(13)]!.impl
    check(s.current.order == ["weekend", "weekend-fix"] && rdRailIDs(s).rail == rdRail, "旧记录：照样出更正卡、卡片栏一样")
    for c in shelf.convs { c.close(animated: false) }
}
// ⑧ 自动任务发回建它的那份对话（RecordDriver.event）：空着开新的一轮、在跑插话 / 排着等它做完、没开着照记录重开、发不回去
let rdEv1 = rdID(21), rdEv2 = rdID(22), rdEv3 = rdID(23)
func rdEvent(_ what: String, interject: Bool) -> RecordEvent {
    RecordEvent(question: "自动任务有新情况：" + what, prompt: "【自动任务 · 发回这份对话】" + what, interject: interject)
}
gR(0.4) {
    rdDriver.eventPoll = 0.2
    let c = rdOpen(rdEv1, "场地的事帮我跟一下", cards: [rdSlot], at: CGPoint(x: vis.minX + 360, y: vis.minY + 200))
    let r = rdDriver.event(rdEvent("场地方回了报价", interject: true), to: rdEv1)
    check(r == .round, "⑧ 开着、空着：作为新的一轮发了（\(r)）")
    let s = c.impl
    check(s.running && s.rounds.count == 2 && s.current.question == "自动任务有新情况：场地方回了报价", "新的一轮，问题那行写的是自动任务发来的（\(s.current.question)）")
    check(AICardReplay.notSaidByUser(s.current.question), "这一轮不算你说了话")
    check(rd.sent.last?.record == rdEv1 && rd.sent.last?.text.hasPrefix("【自动任务 · 发回这份对话】") == true, "Agent 收到的是全文")
    check(s.dock == .float, "它在哪就留在哪（在手边的不收走）")
    // 它正在跑：让插话的插进去，不另开一轮
    let r2 = rdDriver.event(rdEvent("又多了一条反馈", interject: true), to: rdEv1)
    check(r2 == .interjected && s.rounds.count == 2 && s.current.interjections.count == 1 && s.current.interjections.last?.text == "自动任务有新情况：又多了一条反馈",
          "正在跑、让插话：插进这一轮（\(r2)）")
    check(AgentProcessBlock.interjectionsTitle(s.current.interjections.map(\.text)) == "自动任务插了 1 句", "过程块里写的是自动任务插的，不是「你插了」")
    // 让等的：排着
    let r3 = rdDriver.event(rdEvent("第三条", interject: false), to: rdEv1)
    let r4 = rdDriver.event(rdEvent("第四条", interject: true), to: rdEv1)
    check(r3 == .queued && r4 == .queued && rdDriver.eventQueue.count == 2 && s.rounds.count == 2 && s.current.interjections.count == 1,
          "正在跑、让等：排着；后面再来的接在它后面，先后不乱（\(r3)，\(r4)）")
}
gR(0.5) {
    guard let s = rdShell(rdEv1) else { check(false, "⑧ 卡还在"); return }
    check(rdDriver.eventQueue.count == 2 && s.rounds.count == 2, "它还在跑：排着的不发")
    rd.cards[rdEv1]?.setMessage("报价看过了。")
    rd.cards[rdEv1]?.setRunning(false)
}
wR("这一轮做完：排着的第一条发出去", 3) { rdShell(rdEv1)?.rounds.count == 3 }
gR(0.3) {
    guard let s = rdShell(rdEv1) else { check(false, "⑧ 卡还在"); return }
    check(s.current.question == "自动任务有新情况：第三条" && s.running, "它这一轮做完了：排着的第一条开了新的一轮（\(s.current.question)）")
}
wR("下一条让插话的：它又在跑了，插进去", 3) { rdDriver.eventQueue.isEmpty }
gR(0.2) {
    guard let s = rdShell(rdEv1) else { check(false, "⑧ 卡还在"); return }
    check(s.rounds.count == 3 && s.current.interjections.last?.text == "自动任务有新情况：第四条", "排在后面那条让插话：插进新的这一轮")
    // 后端插不进话：让插话的也排着，不为这个停掉正在跑的一轮
    rd.steers = false
    let r = rdDriver.event(rdEvent("第五条", interject: true), to: rdEv1)
    check(r == .queued && s.running, "后端插不进话：排着，不停掉它（\(r)）")
    // 排着的时候卡片被关了：下一眼照记录重开再发
    rd.records[rdEv1] = rdRec("场地的事帮我跟一下", [rdSlot])
    rd.cards[rdEv1]?.close()
}
wR("卡片关了：照记录重开再发", 4) { rd.events.last?.question == "自动任务有新情况：第五条" }
gR(0.3) {
    guard let s = rdShell(rdEv1) else { check(false, "⑧ 照记录重开了一张"); return }
    check(s.dock == .shelf && s.current.question == "自动任务有新情况：第五条" && rdDriver.eventQueue.isEmpty, "重开的那张收在右上角，这一条是它新的一轮")
    rd.steers = true
    // 没开着的
    rd.records[rdEv2] = rdRec("发布的事帮我盯着", [rdSkill])
    let n0 = shelf.convs.count
    let r = rdDriver.event(rdEvent("构建跑完了", interject: true), to: rdEv2)
    check(r == .reopened && shelf.convs.count == n0 + 1 && rdShell(rdEv2)?.dock == .shelf, "没开着：照记录重开一张、直接收在右上角（\(r)）")
    // 发不回去的几种：不开卡
    let n1 = shelf.convs.count
    check(rdDriver.event(rdEvent("没有这份记录", interject: true), to: rdEv3) == .refused(RecordDriveRules.missing), "记录不在了：发不回去")
    rd.keepHistory = false
    check(rdDriver.event(rdEvent("没开对话记录", interject: true), to: rdID(25)) == .refused(RecordDriveRules.missing), "没有这份记录、也没开对话记录：发不回去")
    rd.records[rdID(26)] = rdRec("另一件事", [rdSkill])
    check(rdDriver.event(rdEvent("没开对话记录", interject: true), to: rdID(26)) == .refused(RecordDriveRules.historyOff), "「保存语音与对话记录」关着：发不回去")
    rd.keepHistory = true
    rd.records[rdID(25)] = rdRec("别的事", [rdSkill])
    rd.backendReady = false
    check(rdDriver.event(rdEvent("后端用不了", interject: true), to: rdID(25)) == .refused(RecordDriveRules.noBackend), "后端用不了：发不回去")
    rd.backendReady = true
    check(shelf.convs.count == n1, "发不回去的都不开卡")
}
wR("没开着的那份：接上会话后发了", 3) { rd.events.last?.record == rdEv2 }
gR(0.3) {
    check(rdShell(rdEv2)?.current.question == "自动任务有新情况：构建跑完了", "接上会话：这一条是它新的一轮")
    for c in shelf.convs { c.close(animated: false) }
}
gR(0.4) {
    check(shelf.convs.isEmpty, "后台接着办：都关掉了")
    shelf.onRefresh = nil
}

var tt: TimeInterval = 0
if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "rd" {
    // 只跑后台接着办（调试用；开头那张简单卡片的检查照样跑，跑完再开始）
    later(T + 0.5) {
        runSteps(flowR, 0) {
            log(failures.isEmpty ? "后台接着办演示完成，全部检查通过" : "后台接着办演示完成，失败 \(failures.count) 项：\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
} else if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "4a" {
    // 只跑 4a（调试用；开头那张简单卡片的检查照样跑，跑完再开始）
    later(T + 0.5) {
        runSteps(flow4, 0) {
            log(failures.isEmpty ? "4a 演示完成，全部检查通过" : "4a 演示完成，失败 \(failures.count) 项：\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
} else if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "4b" {
    // 只跑 4b（调试用；开头那张简单卡片的检查照样跑，跑完再开始）
    later(T + 0.5) {
        runSteps(flow4b, 0) {
            log(failures.isEmpty ? "4b 演示完成，全部检查通过" : "4b 演示完成，失败 \(failures.count) 项：\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
} else if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "5b" {
    // 只跑 5b（调试用；开头那张简单卡片的检查照样跑，跑完再开始）
    later(T + 0.5) {
        runSteps(flow5b, 0) {
            log(failures.isEmpty ? "5b 演示完成，全部检查通过" : "5b 演示完成，失败 \(failures.count) 项：\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
} else if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "6r" {
    // 只跑 6r（调试用；开头那张简单卡片的检查照样跑，跑完再开始）
    later(T + 0.5) {
        runSteps(flow6, 0) {
            log(failures.isEmpty ? "6r 演示完成，全部检查通过" : "6r 演示完成，失败 \(failures.count) 项：\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
} else if ProcessInfo.processInfo.environment["ANSWER_DEMO_ONLY"] == "3c" {
    // 只跑视图卡那张（调试用；开头那张简单卡片的检查照样跑，跑完再开始）
    later(T + 0.5) {
        runFlow(0) {
            log(failures.isEmpty ? "视图卡演示完成，全部检查通过" : "视图卡演示完成，失败 \(failures.count) 项：\(failures)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
} else {
    for (d, b) in steps { tt += d; at(tt, b) }
}

app.run()
