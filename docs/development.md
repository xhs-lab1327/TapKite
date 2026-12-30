# 开发指南

使用说明见 [README](../README.md)，原理见 [原理与技术细节](how-it-works.md)。

## 构建与运行

需要 Apple 芯片的 Mac 和 Xcode 命令行工具（`xcode-select --install`），SDK 要 macOS 26 或更新。编出来的应用在 macOS 14 以上运行，随航触控需要 macOS 27 / iPadOS 27。用 `swiftc` 直接编译，不用装 Homebrew 或完整的 Xcode。

```bash
./build.sh            # 构建 build/TapKite.app
./build.sh fast       # 不做优化，编译快很多，适合边改边试（可以加 run、install）
./build.sh run        # 构建并（重新）启动
./build.sh install    # 安装到 ~/Applications 并启动
./build.sh lab run    # 构建并启动触控路由实验程序（TouchLab）
./build.sh dmg        # 打包 DMG（需要自己的 Developer ID，见下）
```

不带 `fast` 的构建要好几分钟，中途没有输出。

`scripts/toolchain.sh` 在编译前检查机器并选 SDK，缺什么会直接说明。macOS 27 SDK 里 SwiftUI 的 `@State` 是宏，对应的插件只随 Xcode 提供；只装了命令行工具 27 时，脚本改用同一份工具里带的 macOS 26 SDK。要指定别的 SDK，设置环境变量 `SDKROOT`。

### 固定签名身份（避免每次重新授权）

临时签名（ad-hoc）每次编译都会改变代码身份，导致「辅助功能」等授权失效。`build.sh` 首次运行时会在 `~/Library/Application Support/TapKite/Signing/` 下创建一个**专用钥匙串**，在里面生成本地自签名代码签名证书。这一步不会改动登录钥匙串，钥匙串密码写在 `build.sh` 里，只用于这个本地证书。

证书用系统自带的 `/usr/bin/openssl` 生成，要换一个时设置环境变量 `OPENSSL`。中途失败会说明是哪一步，并删掉没建完的钥匙串，解决后重新运行即可。签名时钥匙串会临时加进搜索列表，签完恢复原样。

签名的 designated requirement 绑定 bundle ID 和证书指纹，所以重新编译后授权会保留。

### 应用图标与安装背景

[墨锋图稿与生成方法](../Artwork/README.md)在仓库内。常规构建直接使用 `Resources` 下的 ICNS 和菜单栏模板。只有更新美术资源时才需要运行 `scripts/make-icon.swift`。

### 用 Developer ID 签名、打 DMG（可选）

要分发给别人，需要你自己的 Developer ID Application 证书：

```bash
./build.sh devid-import <证书.p12> <密码文件>                    # 每台机器一次：导入到另一个专用钥匙串
./build.sh notary-setup <AuthKey_XXXX.p8> <Key ID> [Issuer ID]   # 可选，每台机器一次：存公证用的 App Store Connect API 密钥
./build.sh dmg                                                   # 打包 build/TapKite-<版本>.dmg
```

- 导入过 Developer ID 后，平时的 `./build.sh` 也用它签名，并开启强化运行时（权限声明见 `Resources/TapKite.entitlements`）。开发版和 DMG 版的签名要求一致，辅助功能、麦克风等授权两边通用。
- 从自签名换到 Developer ID 后代码身份变了，系统权限要重新授权一次。
- 没导入 Developer ID 时 `./build.sh dmg` 会直接报错；导入了但没存公证凭据，会跳过公证，别人第一次打开要在「隐私与安全性」里点「仍要打开」。
- 证书和密钥只存在本机的专用钥匙串里，不进仓库，也不改动登录钥匙串。
- 钥匙串里有好几张 Developer ID 时，用 `git config tapkite.releaseTeam <Team ID>` 登记用哪个团队的。
- `scripts/release.sh --check` 检查这一版能不能发；不带参数就打包、公证，传成 GitHub Release 草稿，看过再公开。

### 自动更新

更新由 [Sparkle](https://sparkle-project.org) 做，只编进正式的 DMG：本机存着更新密钥时，`./build.sh dmg` 才带上它。自己编的版本不带，不联网查更新，设置里也没有这一行。

```bash
./build.sh update-key                 # 看更新密钥，没有就新建，打印公钥
./build.sh update-key 导出 <文件>      # 备份私钥。丢了它，旧版只能靠 Developer ID 核对换密钥后的更新
TAPKITE_UPDATES=1 ./build.sh fast     # 开发构建里也带上，用来试
```

- 版本、地址和公钥写在 `scripts/sparkle.sh`，下载 Sparkle 时核对校验和。私钥在 Developer ID 专用钥匙串里，不进仓库。
- 更新信息 `appcast.xml` 和安装包一起放在 Release 里，由 `scripts/release.sh` 生成并签名。公开草稿后就生效，应用查的是最新那个 Release。
- 旧版按 `CFBundleVersion` 比大小，每发一版都要加。
- 什么时候重启由 `Sources/Updater.swift` 的 `UpdateMoment` 决定。调试时可以用 `defaults write app.tapkite.mac updateIdleSeconds -float 5` 把等的时间改短。

## 主窗口与整理

- [主窗口测试](../Tests/WorkspaceTests/README.md)支持浅色、深色、标准窗口和小窗口。主工作区及手势指南支持 `⌘K` 跨页查找，记忆和记录支持 `⌘F`。
- `WorkspaceLaunch` 分开处理手动打开、登录和首次进入。新安装只检查本机组件，由用户决定是否准备。升级预热产生的失败标记在本机文件检查后仍有效，重新启动和检查都通过才允许 AI 手势。练习在收音及发送前也会检查服务状态。
- 首次引导的「继续」总是进入权限页。麦克风和语音识别都获准后才能开始或跳过练习。辅助功能只在操作其他应用时需要。单独练习途中退出回到来源页，不写入首次完成标志。
- 打开首次范围或完成引导时初始化新用户的项目候选。自动整理要求引导已完成、允许自动整理且保留记录。关掉记录不会修改偏好中的计划时间。手动整理沿用已保存的记录、事项和项目范围。
- 收窄自动整理范围时停止继续扫描并请求取消，后续提交和保存再次检查。每轮整理使用独立目录，不注入 TapKite 的画布和任务工具。交给 TapKite 的只读权限也由 `DreamPolicy` 核对。不能收回已经发出的消息，也不能据此保证后端没有自行执行过操作。
- 在项目根目录运行 `/bin/bash Tests/DreamTests/run-acp.sh` 可复核取消、过期许可、路径与协议握手。[离屏窗口测试](../Tests/WorkspaceTests/README.md)和[练习时序验证](../Tests/PracticeTests/README.md)均有独立入口，不需要打开正在使用的 TapKite。

## 代码结构

架构和规矩见 [AGENTS.md](../AGENTS.md)：先按功能分，功能里面用 Clean Architecture。每个文件属于哪个功能写在 `scripts/modules.json`，`scripts/guard.py` 检查跨功能依赖。

| 文件 | 职责 |
|---|---|
| `Sources/TouchLayer.swift` | 触控层：启停、被动的指针监听、认出来的手势怎么办（轻点、拖动、长按、转发），自愈 |
| `Sources/TouchSurfaces.swift`、`TouchSurface.swift`、`HeaderWindows.swift` | 触控层铺在屏幕上的窗口：桌面层、标题栏触控条、全屏层，什么时候接触摸、什么时候穿透；扫描普通窗口、量标题栏、挪窗口 |
| `Sources/TouchRecognizer.swift`、`TouchHub.swift`、`TouchGestureRules.swift` | 手势识别：数手指、等长按、分滚动 / 捏合 / 滑动；落在本工具浮窗上的手指并进来一起认。多久、多远、几根手指算什么都在 `TouchGestureRules`（纯计算） |
| `Sources/TouchScroll.swift`、`ContentDrag.swift` | 全屏层上的滚动（带惯性）和捏合；窗口内容区长按之后的拖拽 / 右键 |
| `Sources/PointerPressMonitor.swift` | 指针长按（Apple Pencil / 触控板 / 鼠标）：扣住或旁听按下，按住不动就接管，不是长按的交还应用，丢了的抬起补上 |
| `Sources/CursorHider.swift` | 用手指时隐藏鼠标指针；设置窗口接收事件的区域 |
| `Sources/PointerGate.swift` | 主动事件 tap 的独立线程：扣不扣一次按下最多等主线程 80ms（已在处理的 250ms），等不到就放行，已扣下的由它补发给应用；主线程卡住不拖住别的应用的点按 |
| `Sources/PointerHit.swift` | 指针长按时判断按下点下面是什么（桌面 / 普通窗口 / 菜单、程序坞等），跳过点击会穿过的透明覆盖层 |
| `Sources/Coordinator.swift`、`AppWiring.swift` | 装配：建好下面几段、替它们互相转交（`VoiceSessionHost` / `AIGestureHost` / `ComposerSessionHost`）；拿到文字以后交给谁（`handleAI`、执行指令），触控层的回调。启动时的接线在 `AppWiring`，漏接由 WiringTests 查 |
| `Sources/VoiceSession.swift`、`VoiceSessionHost.swift`、`VoiceRules.swift`、`VoiceWarmup.swift`、`VoiceBar.swift` | 一段语音从开始到结束：长按 → 聆听 → 松手 → 识别 → 交出去；交给输入法听写、语音追问、取消都在这里。`VoiceRules` 是纯判断（点哪里放回光标、文字怎么接、多久算漏了松手），`VoiceWarmup` 是长按成立前的准备，`VoiceBar` 认输入法的语音条。别的功能看手指下是什么走 `VoiceAPI.swift` |
| `Sources/AIGestureSession.swift`、`PointedWindow.swift`、`EscKeyWatch.swift` | AI 手势从按下到开始说话（看手指下是什么、服务和授权还在不在、后台取场景）；某点下的应用窗口；听的时候接住 esc |
| `Sources/ComposerSession.swift`、`CarryCapture.swift` | 字条从打开到发出；对话卡片上的「指一处」「截一块屏幕」 |
| `Sources/AgentConversations.swift`、`AgentAsks.swift`、`AskDispatch.swift`、`AskPrompt.swift`、`AgentThread.swift`、`RecordHost.swift`、`ConversationLog.swift`、`AgentInserter.swift` | 对话：开着的卡片和它们的会话；一问接着哪份对话还是新开；说给 AI 的一句是改写还是提问；发给 Agent 的写法（纯函数）；在后台接着办；写对话记录；插入到发起时的输入框。对外的接口在 `ConversationAPI.swift` |
| `Sources/SpeechEngine.swift` | 语音识别（SFSpeechRecognizer + AVAudioEngine），按住说话 / 静音自动结束；长按成立前提前开麦克风留一段预录（`warmUp`）、松手后多听一小段（`finish` 的 `tail`） |
| `Sources/AudioInputDevice.swift` | 用哪个麦克风：列出、挑选、跟着插拔更新；选了就直接从那个设备录（`AudioDeviceRecorder`），跟随系统时才用 AVAudioEngine |
| `Sources/HUD.swift`、`HUD*.swift` | TapKite 风格浮层：触点波纹、聆听卡片、窗口高亮。`HUD` 管什么时候出、摆在哪、什么时候收；数据 `HUDModel`、尺寸和动画 `HUDStyle`、胶囊的界面 `HUDCapsuleView`、面板 `HUDPanel`、波纹 `HUDRipple`、光环 `HUDGlow`、提示音 `HUDSounds`、调试截图 `HUDSnapshots` |
| `Sources/Composer.swift`、`ComposerWindow.swift`、`ComposerLayout.swift`、`ComposerInput.swift`、`ComposerCarry.swift`、`ComposerRouting.swift`、`ComposerCapture.swift`、`ComposerViews.swift`、`ComposerMenuView.swift`、`ComposerStyle.swift`、`ComposerFlight.swift`、`ComposerSnapshots.swift`、`ComposerModel.swift`、`ComposerHotkey.swift` | 字条：AI 手势之后打字的那张小条（和说话的胶囊是两样东西，不属于语音会话）。左边是去向（默认自动，Tab 自己选：新对话 / 某个对话 / 改写输入框；⌘N 直接选新对话，⌘1、⌘2… 选右上角那一排从左往右数第几个对话，`AgentShelf.rowLeftToRight` 给顺序），上面一排是打开时自动带上的那一处（长按处的场景 / 输入框）；写的时候另外带上的是插在光标处的小标签（输入框里的附件字符 `ComposerTokenCell`，删掉 = 不带，发出时换成〔第 2 处：…〕〔附件 1：…〕，编号和提示词里的各块对应）：字条开着时再长按的别处、话筒旁「指一处」按钮点的地方（「＋」里也有；正在写时再按一次唤起的快捷键也是进指一处，`ComposerSession.summonAgain`，正在指时那个修饰键再按一下取消，`ComposerHotkeyMonitor.onTap`）、「＋」里「截一块屏幕」截的图、贴进来 / 拖进来 / 截下来的图和文件；鼠标停在标签上（上面那排的、句子里的都一样）或者点一下，字条旁边出它的预览（`ComposerPreview`：原文开头一段、终端最后几行、截下来的图；没给全的写明还有多少；点出来的留着），抓边能拖，1~6 行自己长高（字条所在的透明窗口比字条大得多，给列表和预览留地方；伸到另一块屏幕上的那一截要裁掉，`ComposerCanvasFit`，不然系统把整个窗口只画在占得多的那块屏幕上、字条开着却看不见），有内容时点别处只是停着，Esc 丢掉的 10 分钟内 ↑ 拿回来，点话筒说的话直接进字条。`Composer` 只把几块接起来（开、停、收、按键）：窗口 `ComposerWindow`、输入框和小标签 `ComposerInput`、带着哪些东西 `ComposerCarry`（纯计算）、摆在哪 `ComposerPlacement`（纯计算）、去向 `ComposerRouting`。`ComposerModel` 是纯逻辑（去向列表和选去向的快捷键、标签上的字、标签的预览给多少原文、另外指的几处怎么写进提示词、连按两下修饰键的判断），`ComposerHotkey` 监听唤起的快捷键（默认连按两下左 ⌘，或录一个组合键）。发出时回到 `ComposerSession.submitComposer`：自己选了去向 / 不在输入框上直接 `ask`，按着输入框的走 `Coordinator.handleAI`（处理中的胶囊接在字条的位置上） |
| `Sources/Core.swift` | 共享类型、设置、日志、坐标换算；`SpaceGuard`：「所有桌面都在」的面板被钉在一个桌面上时补回来（程序坞重启后统一补，拿到前面时发现不在当前桌面也补） |
| `Sources/AppCatalog.swift`、`CommandParser.swift` | 应用目录（本地化名、别名、拼音同音匹配）与中文指令解析 |
| `Sources/CommandExecutor.swift`、`WindowManager.swift`、`SystemActions.swift` | 指令执行、窗口布局（AX）、系统动作与快捷键发送 |
| `Sources/VoiceTyping.swift`、`FocusTracker.swift`、`MicBubble.swift`、`VoiceAX.swift` | 输入框探测、焦点跟踪、麦克风按钮，和它们共用的 AX 小工具 |
| `Sources/TextInserter.swift`、`ClipboardKeeper.swift` | 文字插入（AX / 键入 / 粘贴），粘贴时临时占用剪贴板、稍后放回 |
| `Sources/AppContextReader.swift`、`AppContext.swift` | AI 手势时读长按处的场景（应用、窗口、网页、选中的字、手指按住的内容、截图、终端画面），怎么写给模型看 |
| `Sources/VoiceTypingRules.swift` | 语音输入的纯规则：哪些元素算输入框、文字怎么整理切段、插入前后有没有变、麦克风按钮摆在哪 |
| `Sources/ExternalVoice.swift` | 外部听写引擎预设、快捷键模拟、输入源切换、快捷键录制；按语音键前等多久（`keyDelay`）、松手后语音键晚多久松（`releaseTail`） |
| `Sources/VoiceRouter.swift` | 统一管道：暂存输入框、意图判断、本地编辑、终端光标行替换、改写 |
| `Sources/ACPRewriter.swift` | ACP 客户端的入口：常驻 Codex / Claude Code 适配器进程，改写与 AI 回答（意图由模型判断，顺便判断接着哪个对话问）；后台判断（条件任务的筛选，排在用户的调用后面） |
| `Sources/ACPConnection.swift`、`ACPSpareSession.swift`、`ACPEnvironment.swift` | 一个适配器进程的启动、读写、退出和自动重启，备用 session；找 node、找和下载适配器 |
| `Sources/ACPSession.swift`、`ACPProcessExit.swift` | 完整能力的 Agent 会话：一轮轮地问、插话、停下、问权限，进程没了接回来 |
| `Sources/ACPMessages.swift`、`ACPConfigOptions.swift`、`ACPToolCalls.swift`、`ACPToolText.swift`、`ACPReplyText.swift`、`ACPOptionCatalog.swift` | 纯规则：协议消息的解析和拼装、配置项、工具调用的合并和可读化、提示词和输出清理、可选的模型 |
| `Sources/ACPModelOptions.swift`、`ACPOptionLearner.swift` | 模型、推理强度、权限档位的偏好；记住和提前学好可选的模型 |
| `Sources/AnswerPanel.swift`、`Answer*.swift`、`AgentPart*.swift` | 卡片管理（点别处、触摸转发、胶囊架）`AnswerPanel`；卡片窗口 `AnswerWindow`；基类和外壳 `AnswerCardBase`、`AnswerCardView`；简单回答卡片 `AnswerSimpleCard`（现在只有测试和演示在用）；图标按钮 `AnswerIconButton`；Markdown `AnswerMarkdown`、表格 `AnswerTable`；尺寸和颜色 `AnswerStyle`；对话卡片的零件 `AgentPart*`（思考、计划、工具行、回答正文、输入框） |
| `Sources/CarryPreview.swift` | 带上的一样东西的预览（这一样到底带了什么：是哪儿、原文开头一段 / 终端最后几行 / 截下来的图，没给全的写明还有多少）。字条和对话卡片共用同一份内容（`ComposerPreview`）和同一个视图（`CarryPreviewView`）：字条摆在自己旁边；对话卡片输入框里的小标签，鼠标停 0.35 秒或点一下，在输入胶囊上方开一个小浮窗（`CarryPreviewPanel`，上面放不下就开在下方，太长在里面滚；点出来的留着，再点、接着打字、Esc、那一样不带了、开始指一处都收起；不拿键盘） |
| `Sources/AgentCardShell.swift`、`AgentCardBlocks.swift`、`AgentRail.swift` | Agent 对话卡片：中间一列（问题胶囊 + 锚 / 钉 / 关、往前 N 轮、过程、结论、输入；拖左右边改宽度、拖输入胶囊下沿改高度上限，⇧回车换行；展开的过程 / 往前 N 轮滚过标题那行时顶上钉一条「收起」）+ 卡片栏（摊开 / 收起 / 摞起 / 两列、一摞要拍板的、用过的）、换轮带卡（点卡片按钮另开的、Agent 自己开的一轮全部带过去；你打字开的最多 8 张，留下的结果卡下面一行「还有 N 张留在上一轮 · 拿回来」，拿回来记进卡片状态、重新打开照样在那一轮，规矩在 `AICardReplay.carryPick` / `leftBehind` / `backInto`）、边做边报、交回 Agent 与自动重试、插入到发起时的输入框、卡片下面的标注（长按 / 「说一下」在卡下写，输入胶囊列出写了哪几张，随下次发话带上）、输入胶囊上带的东西（话筒左边「＋」和「指一处」两个钮，图标 / 快捷键和字条共用 `CarryTools`；指的地方、截的图、⌘V 贴的图片和文件各是插在句子里光标处的一个小标签（和字条一样：附件字符 `AgentCapsuleToken`，位置就是说到它的地方，在输入框里删掉 = 不带，发出时换成〔第 2 处：…〕〔附件 1：…〕，`CarryTools.mention`；折行时胶囊跟着长高）；标注、「修改这句」仍是输入框上面一排 `AgentCapsuleChip`；正在指 / 截屏时在别处点的那一下不算「点了别处」，卡片不收起（`isCarrying`）；外壳只管标签和状态，盖在屏幕上接点击的那层、光的动效、截屏、取场景都在 `CarryCapture` 里用字条那一套 `ComposerPicker` / `ComposerFlight` / `ComposerShot`，发话时 `say` 取走，指的几处照首问的写法写成【当前场景】【另外指的第 N 处】） |
| `Sources/AgentCard.swift`、`AgentShellRound.swift`、`AgentShellMetrics.swift` | 上一行外壳拆出来的：对外的一份卡片、一轮的记录、尺寸。其余一块一个类型，外壳（`AgentCardShell`）持有它们、管接线和布局：轮次 `AgentRoundFlow` / `AgentRoundCarry`、输出 `AgentTurnOutput` / `AgentReplyText`、从记录放回 `AgentRecordReplay`；卡片指令 `AgentCardCommands`、点卡片上的按钮 `AgentCardPresses`、边做边报 `AgentLiveUpdates`、交回 Agent 与自动重试 `AgentHandoffState` / `AgentHandoffReducer`（纯函数，时间由 Action 带进来）/ `AgentHandoffStore`（执行 Effect）、权限确认 `AgentPermissionCards`、一摞 `AgentDeckController`；标注 `AgentCardNotes`、插入 `AgentInsertController`、带上的东西 `AgentCarryBag` / `AgentCarryPreview`、改问题 `AgentQuestionEditor`、输入胶囊 `AgentCapsuleController`、打开 `AgentCardOpener`；画布 `AgentCanvasController` / `AgentBlockRepair`；卡片栏内容 `AgentRailContent` / `AgentFolderController`、过程与各段文字 `AgentProcessContent` / `AgentRoundText`、等你看的 `AgentAttention`；尺寸和拖动 `AgentColumnSizer` / `AgentCardDrag` / `AgentResizeEdge`、块的进出 `AgentBlockStage`、顶上那条「收起」`AgentStickyCollapse`。`*Rules` 是不碰界面和时间的规则，测试在 `Tests/AgentShellTests` |
| `Sources/AgentQuestionPill.swift`、`AgentHistoryBlock.swift`、`AgentProcess*.swift`、`AgentConclusionBlock.swift`、`AgentInputCapsule.swift`、`AgentCapsule*.swift`、`AgentCardNoteBlock.swift`、`AgentStickyCollapseBar.swift` | 中间一列的各块，一块一个文件（`AgentCardBlocks` 里是共用的样式和基础视图）。不碰界面的判断是纯规则：过程块怎么排、标题怎么写在 `AgentProcessRules`，输入胶囊右端的钮长什么样、各样摆在哪在 `AgentCapsuleLayout` |
| `Sources/AgentRailModel.swift`、`AgentRailCards.swift`、`AgentRailGeometry.swift`、`AgentCanvasEnlarge.swift`、`AgentRailLegacy*.swift` | 卡片栏：外壳给的内容和报回去的事、卡片和标注的视图、放哪边和边缘虚化（纯规则）、放大看画布。`AgentRailLegacy*` 是以前的排法（摊开 / 收起 / 摞起 / 两列；排出哪些块、多高在 `AgentRailLegacyPlan`，纯规则），只有 `AnswerDemo` 还走，删的时候整组删 |
| `Sources/AgentFolderModel.swift`、`AgentFolder.swift` | 卡片夹（卡片栏的样子；以前是设置里的试用开关，现在应用里只有这一种。以前那种排法——摊成一列、多了摞起来、要拍板的叠成一摞——代码还在 `AgentRailLegacy*` / `AgentCardShell` 里，只有 `AnswerDemo` 把 `AgentCardShell.usesFolder` 关掉时才走，等拍板挪到对话下面做完一起删；设置里「自动堆叠卡片」跟着去掉了）：卡片栏是并排的两块：清单一块、点开的那张卡一块（中间隔 8pt，各按自己的内容定高、顶边对齐，不往对话那一列的高度上拉）。清单按 计划 / 现状 / 已完成 分三栏、一次摆一栏，每件事只在一栏里；点一行，那张卡在清单外侧的阅读区里读（同一个 `AICardView`，`chromeless` 去掉自己的玻璃，撤回的 `keepsWithdrawn` 留着原样只读），清单挨着对话那一列不动。三栏怎么分是纯逻辑（`AgentFolderSort`，只靠 plan / 卡片 / close / drop / 拍板这些现有的状态）；视图住在卡片栏那个窗口里（`AgentRail` 的 folder 模式，两列滚动区空着），外壳在 `AgentFolderController` 的 `folderItems` / `folderModel` 里把各轮的卡收齐。开着时要你拍板的不叠成一摞，等你拍板的自己点开一次，没看过就撤回的不拿掉。对话那一列、拍板放到对话下面、收成一条、摘成便签还没做 |
| `Sources/AgentShelf.swift`、`AgentShelf*.swift` | 1 分钟规则与右上角的胶囊架（一主多副、精简卡、琥珀闪、变淡 / 归档、任务面板）；按记录直接放回胶囊架（`placeRestored` → `finishRestore(as:)`，`AgentShelfArrival`：在跑 / 刚做完没看 / 看过了 / 没看过）、从别处飞过来的终点和落地（`landingSpot` / `arrived`）、归档着的放回胶囊架不展开（`returnToShelf`）、刷新完圆点调 `onRefresh` |
| `Sources/RecordConversations.swift`、`RecordDriver.swift`、`RecordDriveRules.swift` | 只凭对话记录显示的地方（主窗口的日报和周报）让那份对话在后台接着办：约定（`RecordConversations`）、实现（`RecordDriver`，会话和记录由 `RecordDriverHost` = RecordHost 管）、决定做什么的纯函数（走哪条路、按钮还能不能交出去、哪份对话的情况变了、飞行的起止），见下。另一条路是自动任务发回建它的那份对话的一轮（`RecordDriver.event`，走哪条路由 `RecordDriveRules.eventRoute` 定）：那份对话空着就作为新的一轮发（问题那行「自动任务有新情况：…」，`AICardReplay.notSaidByUser` 认得出不是你说的），正在跑时任务让插话、后端也插得进去就插话，否则排着、每 2 秒看一眼、它这一轮做完就发（排队只在内存里）；没开着照记录重开收在右上角；记录不在了、没开对话记录、后端用不了算发不回去 |
| `Sources/AgentRouter.swift` | 长按的一句接着哪个对话问还是新开（规则 + 本地打分 + 快速判断的 route） |
| `Sources/AICardModel.swift`、`AICardProtocol*.swift`（解析、校验、流式、地址、隐藏消息、账本、重放、合并更新各一个文件，见 `AICardProtocol.swift` 开头）、`AICardView*.swift`（按卡片种类和零件各一个文件，见 `AICardView.swift` 开头；按钮写什么、能不能点的判断在 `AICardViewRules.swift`） | AI 卡片：模型（含每张卡以前的几版）、Agent 写的 ```tapkite 块（解析、流式提取、说明、账本）、卡片视图（右下角翻版本）；TapKite 自己办的按钮（`tapkite://`，见下）；`AICardSet` / `AICardSetView`：凭一份对话记录的卡片和状态画出一组卡、能点、写回记录，不用开对话卡片、不用接回会话；`AICardReplay`：照卡片外壳从记录重新打开的规矩重放一份记录（每句用户的话一轮、带卡、更正卡 `id-fix`、放回卡片状态），取出最后一轮卡片栏里的卡（先后、状态、第几轮），外壳的带卡 / 拍过板 / 更正卡 id / 还在栏里也调它；一轮进行中点了按钮又被更新的卡照记录里的 `fixedBy` / `fixedAfter` 出更正卡（`recordedFix`，外壳 `AgentCard.replay` 也调），点按钮另开的、Agent 自己开的一轮不算你开口说了话（`notSaidByUser`） |
| `Sources/AIViewSpec.swift`、`AIViewCard.swift`、`AICanvas*.swift`（沙盒的规矩、网页会话、和卡片的桥、自检、截图、画布视图各一个文件，见 `AICanvasSandbox.swift` 开头） | 视图卡：积木（原生画）与画布（WKWebView 沙盒 + 出图前自检） |
| `Sources/AIViewFlow.swift`、`AIViewFlowView.swift` | 视图卡的关系图积木（flow）：分层排版（纯函数，只依赖 Foundation / CoreGraphics：破环、分层、减交叉、横向坐标、连线轨道、标注、分组框）与原生视图（太高的先露 300pt、点开看全） |
| `Sources/TapKiteMCPServer.swift` | 给 Agent 的本地工具（只听本机）：tapkite_canvas_preview 画布预检，再接上定时任务那几个工具 |
| `Sources/AIAgentSelector.swift` | 按登录 / 订阅情况自动选择 Claude Code 或 Codex |
| `Resources/pi-acp-bridge.mjs` | Pi 的 ACP 转换脚本（Node，无第三方依赖；随应用打包） |
| `Sources/HIDTouchMonitor.swift` | HID 事件系统探针（诊断用） |
| `Sources/SettingsWindow.swift`、`main.swift`、`Workspace.swift` | 菜单栏、手动启动和登录项分流、主窗口、外观、设置绑定与键盘操作 |
| `Sources/Updater.swift` | 自动更新：开关、什么时候可以重启、重启后不弹窗口。Sparkle 只在正式打包时编进来 |
| `Sources/MenuChoice.swift` | 菜单栏菜单里带勾的选项行（AI 后端、模型、推理强度、唤起后、各项开关）：点了不收菜单、勾当场挪过去、跟着变的字当场换；自绘成和系统的行一样（macOS 26 起，更早的系统照旧点了收起） |
| `Sources/WorkspaceOverview.swift`、`WorkspaceLookup.swift`、`WorkspaceRecords.swift` | 概览、最近七天活动及按日跳转、跨页查找、对话与语音详情、来源筛选和删除确认 |
| `Sources/GestureSettings.swift` | 手势开关和它要的权限（麦克风、语音识别、辅助功能）。`SettingsModel` 继承它，引导、练习和手势示范只认它；开关先存进 `Settings` 再通知别处 |
| `Sources/WorkspaceSettings.swift`、`WorkspaceService.swift` | 五组设置、右侧手势预览、用户主动准备本机服务及取消、登录与就绪状态 |
| `Sources/Onboarding*.swift`、`GestureDemo*.swift`、`Practice*.swift` | 主窗口经 `OnboardingAPI.swift` 把 AI 服务状态交给练习。新用户引导、可重播的手势示范、练习桌面、录音互斥、取消及独立 AI 请求。交给 AI 有两种用法（`PracticeWay`：说话 / 打字，就是设置里的「唤起后」）：引导在介绍之后先选一种（两边同时演同一件事），选了打字的不强制要麦克风和语音识别，练习只练 AI 的两个场景——按够了出一张练习字条、打完回车（练习窗口里连按两下唤起键也能直接开始），示范动画和设置 / 手势指南里的预览跟着换成打字版；单指长按的窗口指令、语音输入只有说话这一种 |
| `Sources/History.swift` | 本机语音与对话记录。写入前核对文件身份和内容，显式删除需写盘成功。`History.recordChanged` 携带记录 ID，通知相应视图重绘 |
| `Sources/TaskStore.swift` | 定时任务 / 条件任务的清单（`~/tapkite/tasks`，独立 git 仓库）：定义进 git，运行状态不进（含没跑成之后排着的重试、「需要处理」的标记）；运行记录、探针检查记录每条任务一份（`<任务>/state/.tapkite/`，有上限，后台追加），跨任务的近 7 天汇总。结果去哪是一个菜单（`TaskThread`）：发回建它的那份对话（`origin`，`TaskDefinition.origin` 记着是哪份对话的记录，`busy` 是它正在跑时插话还是等这一轮做完）/ 任务自己的对话（每次新开、同一天、同一周、一直同一份） |
| `Sources/TaskScheduler.swift` | 任务调度：算下一次触发时间、到点排队、一次只跑一个、后台整理在跑就等（你自己的对话在跑不等，到点就跑）、睡过头只补一次；没跑成后到点的重试、等着的修任务从运行状态里排（重启接得上） |
| `Sources/TaskRecovery.swift` | 自动任务没跑成之后：10 分钟后重试一次 → 还不成排一轮让 Agent 查原因、修、再做一遍 → 修不好汇报一次（卡上「再跑一次」「停用这条任务」）、标成需要处理，之后只记不扰；修探针和修任务共用的提示语几段、汇报卡的写法 |
| `Sources/TaskProbe.swift` | 条件任务的探针（跑一次脚本、解析那一行 JSON）和监视器协议 |
| `Sources/TaskWatcher.swift` | 条件任务的监视器：探针按各自的间隔在本机跑（启动 / 睡醒时错开、不叠着跑、这条在跑时不探、出错退避）→ 用快速判断模型筛一道（出错当作通过）→ 交给调度器；探针坏了排一轮让 Agent 修，或告诉用户 |
| `Sources/TaskTools.swift`、`TaskToolArgs.swift`、`TaskToolText.swift`、`TaskTrial.swift`、`TaskProbe.swift` | 确认和试跑的流程、参数变成任务定义（纯函数）、卡上和回给 Agent 的话（纯函数）、试跑的脚本和草稿目录。任务的提出、修改和运行。确认卡只有做什么（Agent 写的 `summary`，存进 `TaskDefinition.summary`）和什么时候两行，变了的写成「原来 → 新的」（`createRows` / `updateRows` / `deleteRows`，卡上排成两列 `AgentPermissionRequest.rows`）；检查脚本、默认只读、工作目录不上卡。条件任务用户点了建才试跑（`proposeTrial` → `startTrial`），跑通直接建好，没通过把原因回给 Agent；同意过的卡记 30 分钟，改好脚本再提不再问（`consents`）。普通定时任务无需试跑。`thread: "origin"`（可选 `when_busy`）= 这条任务是替提出它的这份对话盯的，查到的东西发回它；这份对话没留记录时当场回绝。给 Agent 的说明里写了什么时候该主动提任务（用户让它自己盯着、它自己要说「稍后再看」，第一次出现就提，不等用户说第二遍） |
| `Sources/UnattendedRun.swift` | 无人值守地跑一条任务：只读档的提示语和权限、超时看门狗；按回答末尾的 `TAPKITE-RESULT: show / quiet` 定这一轮有没有东西给用户看（没写、写坏按有），有才存成对话记录、放回右上角；有结果的一轮放进哪份对话由任务的 `thread` 定（`TaskThread`：每次新开 / 同一天 / 同一周 / 一直同一份，默认同一天；`TaskThreadRule.target` 定接不接）——接着的那一轮照旧是干净的后台会话，提示语里带上那份对话之前几轮，结果追加成新的一轮，记录改记这一轮的会话；那份对话开着卡片的先让出来（`Coordinator.holdForTaskRound`：空闲的关掉、接好重新打开，正在跑一轮的这次另开一份）；没跑成的手动的当场放回，自动触发的交给失败那条链；修任务那一轮另按 `TAPKITE-REPAIR: fixed / failed` 和任务目录前后的改动收尾。去向是 `origin` 的不走这一套：`deliverToOrigin` 把查到的东西（`originEvent`：看得见的一行 + 发给 Agent 的全文，没有 `TAPKITE-RESULT`）交给 `deliver`（= `RecordDriver.event`），运行记录里只记一行「发回去了」，发不回去才照常开后台会话、结果接在任务自己当天那份里。运行摘要取最后一次工具调用之后那段回答的第一句（`answer`），不再取到开头那句过程 |
| `Sources/AgentMemory.swift` | 所有 AI 后端共用的记忆 `~/tapkite/memory`（独立 git 仓库）：目录结构、注入给 Agent 的规则和索引、git（一次只跑一组）；开会话的地方报「谁开的、什么时候收尾」的钩子（`MemorySourceHooks`）。记忆分三层的规矩也在这里（`rules`）：项目档案只留几周都不会变的（超过 `fileLimit` 字算写成了流水账）；连着几天在做的项目此刻的样子写在 `now/<和档案同名>.md`（现状：固定六段、整份改写、不超过 `nowLimit` 字，不进索引、不要证据），给下一个接手的会话看；讲给用户听的来龙去脉在事项里，由后台整理写 |
| `Sources/MemorySources.swift` | 来源账本：每个 Agent 会话每一轮什么时候开始 / 停下、用过的工具由会话自己报（`AgentSession.monitor`），一轮停下后在后台看一眼记忆目录（先只比大小和时间），有变化就按那一刻在跑的是谁归属（几个同时在跑看工具调用，分不清记成「这几个之一」，没人在跑是来源不明）、记进 `~/tapkite/memory/.tapkite/sources.jsonl`（不进 git、不给 Agent，有上限），并提交一次 git（信息写来源和改了什么、带对话记录 id 的前 8 位，账本记下提交号）；后台整理期间不插提交，整理结束时统一记成整理后的那次提交，并给这一轮整理写下的条目补记依据的对话（`MemorySourceEntry.basis`，照日报「记忆的改动」那一条：哪次对话、什么时候、你的第一句；只加这个可选字段，观察和提交的做法不变）；项目的现状（`now/` 下的文件）也看、也提交、也记账（键 `now:<文件>`，提交信息写「改了现状 …」），但不是一条记忆：记忆页的清单、「没有证据」、「改了几条记忆」都不算它，也不能单独撤销；升级后第一次那批没提交的单独提交；撤销一次改动（只退这一条的文件、索引行、证据，后来又改过就不动）；git 历史里的线索 |
| `Sources/MemoryEvidence.swift` | 记忆目录里现在有什么（确认过的记忆、候选、证据文件）和每条有没有证据：规范名、去掉类型前缀、证据文件的标题、正文 / 候选行里写的 cases/…，对不上、撞名的不算；「没有证据 N 条」 |
| `Sources/MemoryDream.swift`、`DreamRound.swift`（一轮会话）、`DreamState.swift`（整理状态）、`DreamPlan.swift` / `DreamRunRules.swift`（做什么、该不该跑）、`DreamPrompt.swift` / `DreamLists.swift` / `DreamMaterials.swift`（提示语和材料）、`DreamHandback.swift` / `DreamFinishRules.swift` / `DreamWrapUp.swift`（交回和收尾）、`DreamRunNotes.swift`（运行说明）、`DreamPublisher.swift`（落盘），`MemoryDreamNames.swift` 只留原来的名字转给它们 | 后台整理：每天空闲时（4 点后、没在用电脑）开一个 Agent 会话，六步：记忆 → 事项（改写四段、追加进度；别的项目里等你拍板的、别人找你要办的也能记成事项）→ 只读地核实（在跟的每天都看：先看事项记下的地方，再按人和话题查消息，对不上就改事项；有预算）→ 找过你的人（上次真查到的那一刻以后谁 @ 了你、私聊里谁在等你回，起点由 TapKite 给，`State.inboxSince`，没查成不挪；「整理设置」里能关）→ 没办完的事（被停掉、出错、卡片没点只是线索：「不用接着办」写了理由就认，只有交回没办成的还要依据，`accept`；判断不用办的在「这一轮办完的」里留一行理由，那件今天的对话不算进展）→ 交回 `daily.json`（今天做了什么每件的四样和对话编号 `work`、每件要你接着办的一句关键的话和接下来做什么、对话卡片上跟你说的两三句 `say`）；TapKite 照它和事项文件的前后差写日报文档和卡片（件数、「还有 N 件」、这一轮整理的几行都由 TapKite 数；模型漏了的按记录 / 事项文件补、记进运行明细）。今天做了什么：漏写的兜底不编（因为什么 = 你的第一句、做了什么 = 对话最后的结论，另外两样不显示），写成空话的当没写，没归进哪件的新对话各补一件，按事项分组、算要紧的程度挑出上卡的几件（`workItems` / `workGroups`）。要你接着办的按钮由记录里的事实定（`nextAction`：交回没成功 / 做到一半断了 → 接着办，有没拍的板 / 点了稍后 → 去拍板，只剩回头再说 / 助手在问 → 接着聊），接着办发的那句话由 `resumeMessage` 拼（以你的口吻、停在哪按记录现算、做到哪和接下来做什么照日报写的、先看一眼现在的样子）。对话卡片上那几句：模型写的 `say` 过了把关（`sayProblem`：太长、带路径 / 命令 / 对话 id / 内部说法 / 大段英文、列表加粗、寒暄、空话都不用）才用，不然用 TapKite 按事实拼的句子（`fallbackSay`），原因只进运行明细。记忆的改动按 git 差异核对（`memoryLines`）：每个改过的记忆文件、每条候选（`LEARNING.md` 按条拆）一条，讲清改了什么、为什么（你的原话；写成「根据对话更新」这种空话的当没写）、来自哪次对话（模型交回摘录编号）；模型漏了的按差异和这一轮的证据文件补，都没有就写「没有说明原因」，候选去掉又新建同名记忆的合成「从候选升上来」，差异里没有的丢掉，补了什么、丢了什么只进运行明细。收尾提交前补两样：四段里被写丢的沿用上一次的、「接着聊这件」开的对话记进那件的相关对话（`repairMatters`）。跨天的记账（判断要有依据才认、认了的只在那一份日报里出现一次、「不用了」及其撤销、上次写的四样）、调度（开始前查网络和后端、总时长 / 多久没进展、没做成不出日报也不弹、过一会儿再试、当天都没做成第二天说一次、上一份没看被新的取代；钟点是在电脑睡着 / TapKite 没开时过去的：醒来、启动后等 90 秒就补跑，不等 10 分钟空闲，每天最多补一次，补完时你正用着电脑汇报先以圆点放在右上角、离开过再回来才弹）、周一（这一周第一次做成时）多出上一周的周报。「其它项目的进展」开着时，开始前在后台扫一遍别的 Agent 的会话（`AgentScan`，不在主线程），摘录写进这一轮临时目录的 `agents.md`，提示语里有活动才多出那几处（关着、没活动时一个字不提），可以查证的项目在第 3 步只读地看交付到哪，每个项目可以交回「等你定的」（`asks`）。做完了没有由 TapKite 数（`gaps`：日报交了没有、pending 的每件判断了没有、到期的事项核实了没有、看没看谁找过你、项目写了没有），缺了追一句让它接着做（最多 `DreamBudget.maxNudges` 句，追过什么进运行明细，还没核实到的事项在「这一轮整理」里点名）；日报没交回算没正常结束（不出日报、不挪水位），当天下一次换一个登录着的后端试（`pickAgent`；设置里选的后端不支持自动执行时也换），日报末尾写明这一轮是谁整理的；整理那一轮的推理强度不低于 high（`ACPAgentPrefs.tidyEfforts`）。收拾（记忆只增不减会坏）：开始前 TapKite 按字数挑出写长了的记忆和现状（`tidyTargets`，超得最多的在前，一晚最多 `DreamBudget.tidyFiles` 份）、候选里已经采用成技能的和只出现过一次放了 `staleCandidateDays` 天的（`candidateSweep`），写进这一轮的 `tidy.md`；提示语第 1 步有该收拾的才多出「收拾」那一条（整份重写：进度挪去现状、被取代的只留最新、重复的合并）和 `tidy` 字段（压不下来的写为什么留着），现状怎么用那一条一直在；做完 TapKite 再数一遍字数（`tidyOutcome`：收到上限以内或短了两成算数，没动也没交代的进 `gaps` 追一句）；日报「记忆的改动」里写「收短」和从多少字到多少字（原因 TapKite 自己写，不算漏写），现状的改动不一条条列、只进运行明细，「这一轮整理」多一两行（收短了几条、没收下来的点名、放久了的候选问一句留不留——一条只问一次，记在 `State.askedCandidates`）。自动任务的建议：材料里多一份 `ideas.md`（已有的任务、之前建议过的），模型在 daily.json 的 `tasks` 里写该交给 TapKite 自己盯着的事（做什么、什么时候、为什么、怎么查），TapKite 过一道（`taskIdeas`：没写全、提过的、已经有的不要，一晚最多 `DreamBudget.taskIdeas` 条），日报里一张卡（`DreamCardID.task`），点「建这条任务」这份日报的对话在后台照那句话用 `tapkite_task_create` 提出来、TapKite 再放确认卡；建议过的记在 `State.suggestedTasks`，不再提 |
| `Sources/AgentSessions.swift`、`AgentSessionsConfig.swift`（设置）、`AgentSessionModel.swift`（数据）、`AgentSessionReader.swift` / `AgentSessionRounds.swift`（读和拼轮次）、`AgentSessionClaude.swift` / `AgentSessionCodex.swift`、`AgentSessionProjects.swift`（归项目）、`AgentSessionScan.swift`（扫一遍、截摘录） | 其它项目的进展的摘录（不调模型）：来源协议 `AgentSessionSource`（Claude Code：`~/.claude/projects/<目录>/<会话 id>.jsonl` 只看这一层；Codex：`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`，三种格式），每轮 = 人打的那句 + 下一句人话之前 Agent 最后一段文字回复（`AgentHuman`：工具结果、isMeta、子任务、系统注入的标签、压缩后的续接摘要、钩子输出、打断标记、出错提示都不算人话）；流式读、字节上先筛行再解析、太长的行跳过、整轮有时间上限、每个文件记下读到哪（`~/tapkite/.tapkite/agent-sessions.json`）；按项目归（git 仓库根，worktree 归到主仓库；TapKite 自己只跑 `git rev-parse`）；不算的（TapKite 自己的、临时目录、没勾的 Agent / 项目，没见过的新项目有活动才点名）；摘录的预算（每句、每个项目、整节两万字，超了留头一轮和最近几轮）；最要紧的几个 git 仓库标「可以查证」、写明项目目录和各个 worktree；设置 `AgentSessionsConfig`（默认开启，已关闭或取消勾选的选择保留。首次查看范围、完成引导或旧用户第一次整理时确定近 14 天的范围。`discover` 查找会话文件并核对首尾有限区间的事件日期，文件同步时间不能证明项目近期活跃。只有选中来源与项目的交集才参与摘录。即使第一次没有项目，也不自动纳入后来出现的项目。发送提示语前再检查一次范围）。只依赖 Foundation，探针 `Tests/AgentSessionsProbe` 单独编它 |
| `Sources/DreamProjects.swift` | 日报 / 周报里「其它项目的进展」：模型按项目交回做了什么、停在哪、有依据时交付到哪一步（还在改 / 提交了 / 提了合并请求 / 合了 / 发版了）；TapKite 核对（不在摘录里的丢掉、漏写的用最后一轮的回复兜底、空话和带路径的当没写、交付那句只查空话和长短不核对真假、最后一轮没回完 / 被打断由 TapKite 照记录写、事项真有的才留），只进运行明细；日报一节（在「今天做了什么」后面）、一张清单卡（一个项目一行、两个以上带序号、不放按钮，多了写「还有 N 个在日报里」）、周报按项目汇成一周（每天做了什么、交付从哪走到哪）；「这一轮整理」里看了几个项目、没算进来的新项目点名；整理那一轮不许看的目录（没勾的项目，`projectOffLimits`） |
| `Sources/Matters.swift` | 事项 `~/tapkite/matters`（独立 git 仓库，TapKite 提交）：一件事一个 Markdown——先用固定四段讲这件事（`MatterStory`：遇到的问题 → 想做到什么样 → 怎么做 → 结果和收益，随事情推进改写；`Matter.problem / goal / approach / outcome`），再是去哪看、相关对话、进度（只追加的流水），frontmatter 里是标题、一句话、状态、现在到哪、下一步 / 在等什么；`INDEX.md` 由 TapKite 生成；解析（宽容，格式问题记下来：空着 / 空话 / 太长的段）、写出（`MatterFile.render`，读写往返一样）、只改一段不动别的（`settingSection`）；旧格式只有「背景」的照样读（当成「遇到的问题」，`background` 是只读的兼容属性），整理时由 Agent 补齐；整理前后的差（新建 / 新添的进度 / 改写了哪几段 / 办完 / 又打开），到了该核实的（`MatterStore.due`：没办完、今天还没核实过的——进行中、等别人的每天都看，搁置的到了复查日或隔三天才看）、四段没写全的那几件；`MatterChat`：「接着聊这件」的开场话和事项 id 标记；主窗口的「事项与日报」改状态（`MatterStore.setStatus`：只动 frontmatter 里状态那几行、进度末尾加一条——用 `appendingLine`，四段的新格式、只有「背景」的旧格式都一样——重新生成索引、提交） |
| `Sources/DreamGuard.swift` | 后台整理的规矩和看门狗：命令分类（只读 / 写记忆、事项、日报的目录 / 对外的；heredoc 写进记忆目录不算对外；不认识的命令行工具按子命令分——查询算只读地看了一眼、占核实的预算、写进「查了哪些地方」，发送 / 新建 / 修改 / 删除的算对外、拦下；解释器脚本自己发网络请求才算对外，只是把带网址的字写进文件不算；`then` / `do` / `else` 后面的命令照样分析）、权限自动答（只许写记忆、事项、草稿、日报和这一轮的临时目录；整理用独立目录，拒绝直接读取其它 Agent 会话原件的授权请求。「其它项目的进展」对已知且未勾选的目录做限制，已有事项明确引用的核实来源仍保留。仅能处理后端提交给 TapKite 的请求）、核实的预算（可以查证的项目每个另加几步、整个另加几分钟，整轮总时长不变）、墙上时钟的看门狗（睡一觉醒来马上看出超时）、开始前的检查、当天的重试和调度（`DreamSchedule.decide` 是纯函数：钟点、空闲、有没有对话在跑、锁屏、醒来 / 启动的时间、当天补跑过没有、补跑出来放在右上角的那份汇报看过没有，都从参数进来；`trigger` 写日志里是哪一种触发，`presentation` 定补跑完的汇报怎么出现） |
| `Sources/DreamReport.swift`（数据）、`DreamReportLayout.swift`（结构）、`DreamReportText.swift`（文档）、`DreamReportCards.swift`（卡片）、`DreamWeekly.swift`（周报）、`DreamReportStore.swift`（落盘）、`DreamReportHTML.swift`（网页） | 日报 / 周报：先说关键、讲法固定、细节往后放——文档开头两三行（要你动手的点名、今天最大的进展、卡着的，`keyLines`），段落按「要你接着办的 → 今天做了什么 →（其它项目的进展，开着且有活动才有）→ 办完的 → 在跟没动的 → 记忆 → 这一轮整理」排；要你接着办的每件先一句关键的话再四样，第四样是按钮那一行（「点「接着办」：…」，说的是那个按钮真会发生的事，`DreamNextAction`），下面一行不起眼的「打开对话」；今天做了什么每件是今天的一段工作，固定讲四样（`DreamWorkStory`：因为什么 → 做了什么 → 为什么这么做 → 结果和收益），按事项分组（组头一行现在到哪、下一步，事项整体的四段不重复）、不属于事项的归「其它」，每件下面是它的对话入口（`tapkite://conversation/<id>` 的链接，看得见的字是时间和第一句；记录渲染时已经不在了的不写链接）；几件事的清单一件一行、两件以上带序号（文档「1. 」、卡片行左边 `1.circle`），只有一件不编号，标题旁的件数和行数一致；文档里不写内部说法（谁写的、照上次的、按记录的），这些和完整的运行明细只进元信息；结构校验（件数、四样、按钮那一行、对话入口）、和卡片对一遍、和元信息对一遍；卡片（要你接着办的每件一张：关键 + 四样 + 按钮按三种分：接着办（`tapkite://resume/`）+ 打开对话 / 去拍板 / 接着聊（`tapkite://conversation/`）+「不用了」，记录不在了只留「不用了」；日报入口每一类只报数和最要紧的一件，放不下的写「先列 4 件，还有 2 件在日报里」；今天做了什么最要紧的几件各一张：四样 +「接着聊」「看这件」；办完的、在跟的清单；记忆的改动一条一行带序号，小字「改了什么 · 为什么」，按钮「看那次对话」（依据的记录还在才有）「看这条记忆」（`tapkite://memory/`）「撤销」，最多列 5 条，多的写「先列 5 条，还有 N 条在日报里」；文档里每条写全改了什么、为什么、来自哪次对话（链接，记录不在了如实说）和证据文件名）；周报（每件事项这一周的四样由日报元信息里每件工作汇成：做了什么一件一行、取舍只留不是「照你说的做」的、结果和收益写这一周从哪到哪、对话列最主要的三次和「还有 N 次」；零散的事一段；按事情做的那天归周，以前的日报那几天少讲不报错）；存取（`~/tapkite/daily/`、`~/tapkite/weekly/` 下一份 `.md` + 一份元信息 `.json`，卡片和卡片状态只在那份整理的对话记录里）、打开时的网页、`DreamCards.extract`：凭记录取出这份日报的全部卡片（照外壳重放，`AICardReplay.collect`：每一轮还在的都算，对话里接着问了一句、那一轮只带过去 8 张，设置页的日报照样一张不少）。文档有哪几段、各叫什么、锚、每件怎么写（`DreamReportLayout`：段落、小标题的写法和认法、开头几行的小标题和认法）、整理出的卡片 id 和分组（`DreamCardID`）只在这里定一次，文档、卡片、落盘时的核对、主窗口的「事项与日报」都从这里取——改讲法只改这里，日报页跟着变（`DailyPageTests` 开头「防再次对不上」几节会先报出来） |
| `Sources/MemoryPage.swift`、`MemoryPageStore.swift`（数据）、`MemoryPageDisplay.swift`（要显示什么）、`MemoryPageParts.swift`（零件） | 记忆、技能和候选条目的搜索与阅读，依据对话、证据和历史。发给 AI 前预览并核对文件，外部改动后需重新确认。后台整理入口保留时间表 |
| `Sources/DailyPage.swift`、`DailyStore.swift`（数据）、`DailyDisplay.swift`（要显示什么）、`DailyAgenda.swift`、`DailyArchive.swift`、`DailyMatter.swift`、`DailyReader.swift`、`DailySections.swift`、`DailyProjectsPage.swift` | 分栏选择事项、日报和周报。保留报告原文和卡片。工作摘要可展开至决策和原对话，项目进展按项目展开。事项支持查看时间线、来源与返回。可输入或听写追问草稿 |
| `Sources/RecordConversations.swift` | 只凭一份对话记录显示的地方（日报页）让那份对话在后台接着办事的约定：`send` / `activity(of:)` / `reveal`、`activityChanged` 通知；实现的一方启动时设 `driver` |
| `Sources/MarkdownText.swift` | 主窗口里显示 Markdown 的地方共用（对话记录、记忆页、日报页；缩进的子项缩进一格） |
| `Sources/TasksPage.swift`、`TaskDetailView.swift`、`TasksDisplay.swift`、`TasksPageRecords.swift` | 列表页、点开一条的右栏、要显示什么（纯函数）、从清单读出来的记录。自动任务的创建、启停、运行和上次结果（结果接在一份对话里的，取这一次运行追加的那一轮）。详情里能改「结果放在哪」。可查看探针、策略、失败和修复过程。任务移到废纸篓后保留原对话 |
| `Sources/TrackpadContacts.swift` | 触控板上此刻有哪些手指（按住说话时分辨按键弹起和真的抬手） |
| `Sources/Permissions.swift` | AI 助手用到的系统权限（屏幕录制、文件夹、控制其它应用）的查询与申请 |
| `Sources/PermissionGuide.swift`、`PermissionGuideModel.swift` | 权限引导条：`AIPermissions.openPane` 打开隐私面板后，在「系统设置」窗口底部贴一条（窗口位置用 CGWindowList 查，不要辅助功能权限）。辅助功能、屏幕录制两项条上有一行本应用，能直接拖进列表；其余几项只说该拨哪个开关。只在「系统设置」在最前面时露面，开好了（查得到的那几项）自己收起、回到本应用。`PermissionGuideModel` 是纯逻辑（每项要做什么、贴在哪、什么时候露面） |
| `Sources/Glow.swift` | 流光（Metal 着色器） |
| `Sources/MicLevelMonitor.swift` | 只听音量的麦克风（交给输入法听写时给胶囊的声纹用） |
| `Sources/UIText.swift` | 命令行 `--ui-text`：按顺序读出某个窗口界面上的文字（给 Agent 用） |

### 卡片上 TapKite 自己办的按钮（`tapkite://`）

卡片上 `do: open` 的按钮，地址是 `tapkite://…` 的不交给系统打开，是 TapKite 自己办的一件事（后台整理汇报卡的「接着办」「去拍板」「接着聊」「打开对话」「不用了」、日报 / 周报上的「打开日报」「看这件」「接着聊这件」、「记忆的改动」上的「看这条记忆」，自动任务汇报卡的「再跑一次」「停用这条任务」）。办完卡片上看得出来：

- **入口**：上层在 `AICardLinks.shared` 按地址登记「怎么办、结果是什么」（`main.swift` 里每种地址一小段，按登记的先后认）：
  `links.on(AICardProtocol.dismissID) { id, done in …; done(.done(line: "不再提醒", settles: true, undo: AICardProtocol.undismissLink(id))) }`。
  新加一种地址只在这里登记一条，卡片外壳和视图不用改；纯导航的（打开日报、打开某件事项）报 `.navigated`。「打开日报 / 周报」「看这件」打开主窗口的「事项与日报」、选中那一份 / 那一件（`DailyPageNavigator`）；日报页里自己画的卡片上点这几个不出页面，直接在页里跳。
- **结果三态**（`AICardLinkOutcome`）：`.done(line:settles:undo:)` 办成（`settles` = 了结这件：清单的这一行变淡、标题划掉，结果写在行里，带 `undo` 地址的旁边给「撤销」；决策卡上卡片级的按钮了结 = 拍了板、收进「用过的」；了结的是「不用了」（`tapkite://dismiss/`，`AICardView.dismissed`）时整张卡 / 那一行画成取消了的样子：琥珀点换成灰点、标题变淡划掉、正文变淡，别的按钮只剩灰字不能按（接着办、去拍板都是），只有「撤销」和不起眼的「打开对话」能点，撤销了回到原样；「再跑一次」「停用」那种了结不算取消。「接着办」交出去了（`tapkite://resume/` 报 `.done`、不了结）按钮画成在办的样子：蓝的 ↗「已交给 Agent，在右上角」，不是办完的 ✓）/ `.failed(原因)` 没办成（行里写原因，按钮还能再点）/ `.navigated` 只是去了别处（这一行不变）。
- **谁点都走同一条**：`AICardLinks.press` 查重（在办的、办成了的不再办）、标在办、交给入口、按结果改 `AICardState.links`。对话卡片外壳经 `performOpen(.tapkite)` 交过去（演示里替换 `performOpen`），只凭记录画的一组卡经 `AICardSet.press`。「撤销」也是一次 press（`action.tapkite == .undoLink`）。
- **状态**：结果存在 `AICardState.links`，跟着卡片状态进对话记录（`AICardStateRecord.links`，键「第几轮/卡片 id」），重新打开时照旧是点过的样子。只凭记录画的一组卡点过以后用 `AICardSet.storing(into:rounds:)` 写回同一份记录。
- **几处显示同一份记录**：press 办完发 `AICardLinks.changed`（带对话记录 id，`AICardLinkEvent`），显示着同一份记录的对话卡片 / `AICardSet` 把同一个结果记进自己的状态、当场重画，再各自存回记录。
- **只凭记录画、要交回 Agent 的按钮**：交给这一组的 `AICardSet.exit`（日报页：`RecordConversations.driver.send(.action(…))`，带上那张卡在屏幕上的位置和样子；没接的原因借 `failed` 画在那张卡下面、不写回记录），没设就是全局的 `AICardSet.agentExit`（返回接没接；接了按钮进「在办」）。没人接：这类按钮灰的，卡片底下「到对话里继续」（`AICardView.sessionless`）。`AICardSetView.activity` 显示「正在办：…」（日报页用自己的状态条，不用它）。
- **打开对话**（`tapkite://conversation/<对话 id>`）：要你接着办的卡上的「去拍板」「接着聊」「打开对话」、今天做了什么每件的「接着聊」、文档里的对话链接都是它——把那份对话按记录打开拿到手边（`Coordinator.openConversation`），什么都不发，报 `.navigated`；记录不在了报没办成。
- **接着办**（`tapkite://resume/<对话 id>`，`AICardProtocol.resumeLink / resumeID`）：只出现在 TapKite 按记录判断助手自己能接着做的那几件（交回没成功、做到一半被停掉 / 出错 / 最后一句没回答）。`main.swift` 交给 `DreamResume.perform`：照现在的记录再核对一遍，拼好一句看得见的话（`MemoryDream.resumeMessage`：接着办哪件、上次停在哪、做到了哪、接下来做什么、先看一眼现在的样子再接着做），经 `RecordConversations.driver.send(.text)` 发给原来那份对话（同一个会话、同一个权限档，和你自己回去说一句一样），对话以圆点出现在右上角（从指针 / 那张卡飞过去），报 `.done(line: "已交给 Agent，在右上角", settles: false)`；不是那种的、记录不在、正在办、没接都报 `.failed(原因)`。后台整理那一轮只写出这个链接，从不发消息、不按链接（`DreamTests` 用源文件钉住）。
- **看这条记忆**（`tapkite://memory/<键>`，`AICardProtocol.memoryLink / memoryKey`；键是记忆文件名，候选写 `cand:<名字>`，百分号编码，不认带 `..` 的）：日报「记忆的改动」那张卡每一行都有（删掉了的那条没有）。`main.swift` 打开设置的记忆页、交给 `MemoryPageNavigator` 选中那一条，报 `.navigated`；找不到（之后又删了）就停在记忆页。
- **事项新对话**（`tapkite://matter-chat/<事项 id>`）由 `SettingsModel.previewDiscussion` 统一处理。旧报告的「接着聊这件」链接也先预览。`MatterChat.opening` 生成包含事项标记、进展和来源路径的消息，要求只讨论。用户确认后，`confirmMatterDraft` 核对预览 ID，消费一次快照，再交给 `Coordinator.askAgent`。取消、关窗和切页都会丢弃预览。

### 只凭记录显示的地方在后台接着办（`RecordConversations`）

主窗口的日报和周报只凭一份对话记录显示；点了要交回 Agent 的按钮、或在页面里接着问一句，那份对话照样「住」在右上角那一套里，页面只是另一个观看处。约定在 `RecordConversations.swift`，实现是 `RecordDriver`（启动时 `main.swift` 设给 `RecordConversations.driver`），会话、对话记录、后端由 `RecordDriverHost`（RecordHost）管。

- **`send` 走哪条路**（`RecordDriveRules.route`）：
  - 记录不在了、「保留对话记录」关着、空的一句、不用交给 Agent 的按钮（打开 / 复制 / `tapkite://`）、卡片属于别的记录 → `.refused(原因)`。
  - 开着一张对话卡片、接上了会话 → 就在那张上发，它在哪就留在哪（手边的不收走、展开着的不收回）；归档着的照接着问的规矩不再归档，但放回胶囊架收着（`returnToShelf`，不展开、不拿到手边）。它正在跑：照对话卡片里运行中再发的规矩，话是插话、按钮的隐藏消息插进这一轮（不拒绝）。刚按记录重开、还在接回会话 → 不接（稍后再试，和对话卡片里没连上时点按钮一样）。
  - 没有开着的、后端能用 → `AgentConversations.reopenOnShelf(as: .running)`：按记录重开一张、直接收在胶囊架上（不经过手边、不抢焦点），接回原来的会话；接不回照老办法新开一个、第一句前面带上文字记录（`ConversationLog.primer`），接上后发。会话都接不上：卡上一行出错，当成刚做完没看找你（`AgentShelfArrival.afterFailure`）。后端用不了 → 不接。
  - `.text` 和在输入胶囊里打这句一样（`onFollowUp` → `AgentConversations.say`）；`.action` 和在卡片上点同一个按钮一样（`AgentCardShell.cardAction`：按钮在办、【卡片操作】隐藏消息、等回报、自动重试），只是不进一摞的 5 秒撤销期（页面上看不见撤销）。点之前查按钮还能不能交出去（`actionRefusal`：卡不在了、过时 / 撤回 / 结束了、在办、办过了、刚更新了；没开着的照记录重放查）。发出去时眼前没拍的板算你看过了（页面上看的就是这些卡），等你确认的权限照样催。
- **之后全照胶囊架的规矩**：要确认权限、要拍板、做完了 —— 琥珀、原地展开精简卡等，和别的对话一样；唯一不同是开头直接收在架上开始跑。
- **圆点和飞行**：一开始办圆点就出现（彩虹在转）。`from` 有值、没开减弱动态效果：从发起处飞到这个对话现在在的地方（`AgentShelfFlight.fly`，起止由 `RecordFlight.plan` 算）—— 收着的飞进它的圆点（新放上去的圆点先藏着、落地才露出来、弹一下；飞的这一会儿算「正在飞」，做完了落地后再找你），展开着 / 在手边的飞到问题胶囊；设置窗口和胶囊架不在同一块屏幕时，从胶囊架那块屏幕上离起点最近的地方飞一个圆点进去（覆盖窗口跨不了屏幕）。不飞时圆点直接出现。先发，动效并行。
- **`activity` / `activityChanged`**：开着的卡现在的样子 —— `running` = 圆点在转（`isWorking`）、`step` = 圆点展开成胶囊时写的那句（`shelfStatus().line`）、`needsUser` = 圆点琥珀的那种等你（`needsYou`：等确认权限、点开以后才有的没拍的板 / 没成功的交回）；没有开着的卡 nil。胶囊架每次刷新圆点（每 0.25 秒、状态一变马上）调 `AgentShelf.onRefresh`，`RecordActivityTracker` 比一下：开始跑 / 停下 / 开始 / 结束等你、开了 / 关了马上发，只有「这一步」的字变了最多 1 秒一次（Agent 想的那几句是流式的）。
- **`reveal`**：`Coordinator.openConversation`（开着的拿到手边，还在接回的也算开着；没有就照记录打开）。
- **按记录直接收进胶囊架的统一入口**：`AgentConversations.reopenOnShelf(_:as:)`，`AgentShelfArrival` 说放回去之后是什么样子 —— `.running`（设置页在后台接着办）/ `.fresh`（自动任务的结果 `presentBackgroundResult`：照刚做完的规矩找你）/ `.seen`、`.unseen`（重启放回上次开着的）。

## 测试

```bash
scripts/test.sh                        # 自动测试，全部
scripts/test.sh TaskTests RouteTests   # 只跑几项，名字见 scripts/test.sh --list
```

`scripts/test.sh` 收的是不需要图形界面、麦克风、网络、AI 账号和已装应用的测试（`PiBridge` 和 `OfflineACP` 两项要用 Node.js 22 或以上）。它把源码编成一个库，各项测试链接它，默认同时跑 4 项（`TAPKITE_TEST_JOBS` 可改），日志在 `build/tests/`。新加这类测试时，把名字加进脚本开头的 `LINKED`，在 `Tests/counts.txt` 登记查了多少条，并在 `scripts/modules.json` 里写上它管哪个功能。`--changed` 只跑改动涉及的几项。`TAPKITE_TEST_COVERAGE=1` 跑完后用 `scripts/coverage.sh` 看哪些源码没有覆盖。

每次推送到 main 和每个 PR，GitHub Actions（`.github/workflows/build.yml`）会构建应用并跑这个脚本，不用任何密钥。下面其余的测试要开窗口、读本机应用或调用 AI，只能在自己的 Mac 上手动跑。

[主窗口离线检查](../Tests/WorkspaceTests/README.md) 从隔离样例启动专用测试程序。运行 `Tests/WorkspaceTests/with-fixtures.sh` 会生成日报、记忆与任务数据，编译主程序的声明并检查导航、历史、设置和交互。`TAPKITE_WORKSPACE_MODES` 可选 `light dark small-light small-dark`。`TAPKITE_WORKSPACE_PAGES` 设为 `interaction`、`edges` 或 `trial` 可分别验证窗内操作、异常恢复、建 / 改任务的确认卡和「正在试跑」。

[语音练习测试](../Tests/PracticeTests/README.md) 将拾音和服务替换为本地输入。离线测试无法验证设备音质、用户实际授权、外部听写、在线模型可用性或随航事件。

```bash
# 指令解析与应用匹配（使用本机真实应用目录）
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/AXSupport.swift \
  Sources/AppCatalog.swift Sources/CommandParser.swift Tests/ParserTests/main.swift -o build/parser-tests && ./build/parser-tests
```

各项测试查什么如下。单独编译的命令写在各自 `Tests/*/main.swift` 的开头，没写的（`ExecutorTests`、`RouterTests`、`VoiceTypingTests`）用 `scripts/test.sh` 跑：

- `ExecutorTests`：窗口几何、快捷键解析、按键序列
- `RouterTests`：语音意图判断
- `VoiceTypingTests`：按钮定位、文本分段、剪贴板快照
- `PointerHitTests`：指针长按的命中判断（菜单、程序坞、透明覆盖层、本工具的卡片），手势的判断（`TouchGestureRules`：滑动、滚动 / 捏合、点一下再按住、滑开取消、事件晚到多久、滚动和惯性）
- `MenuChoiceTests`：菜单里点了不收起的选项行。默认不开窗口：行的尺寸和系统的行对不对得上（拿系统菜单自己报的大小比）、勾那一栏留没留出来、菜单开着时就地更新（种类没变的不换行、变了的整层换）、点一下的回调；`live [目录]` 真开三个菜单各不到一秒（主屏幕右下角，不碰鼠标键盘）：合成出来的窗口里，同样内容的系统行和自绘行裁出来逐像素比（平时、选中、带小字），往自绘行上点一下菜单还开着、勾挪过去，全都没勾时系统的行也留着勾那一栏。换了系统大版本后先跑一遍 `live`。主程序 `--menu-dump` 打印整棵菜单（⟲ 标出点了不收的行），并核对照现在的设置再建一份去更新时各行都是就地改
- `UpdaterTests`：自动更新里什么时候可以重启、重启后弹不弹窗口、设置和菜单里怎么说（不带 Sparkle，不联网）
- `HUDDemo`：浮层演示
- `ComposerTests`：字条的纯逻辑——去向列表和左边那一小块、选去向的快捷键（⌘N / ⌘1~9）、带上的东西的标签和预览（原文给多少、还有多少没给）、交给 Agent 的话里「另外指的几处」和附件、没发的草稿留多久、连按两下修饰键（和单按一下）、指一处的那几句说明、快捷键设置怎么解读、字条的窗口别伸到另一块屏幕上、带着哪些东西（`ComposerCarry`）、按了回车能不能发、字条摆在哪（`ComposerPlacement`）
- `ComposerDemo`：字条的面板。`snapshot <目录>` 离屏画出各个状态（主程序 `--composer-snapshot <目录>` 同样）；`selftest [目录]` 真开面板走一遍（不拿键盘焦点）：打字长高、带东西换行、Tab 选去向、⌘N / ⌘1、⌘2… 选去向、鼠标停在标签上出预览、再按一次快捷键进指一处、发出的内容、Esc 留草稿再拿回来、输入框上选改写、说话进字条，接着两块屏幕上下排着时字条开在上面那块的底边附近、系统把窗口算在哪块屏幕（只有一块屏幕时这一步跳过）；`live` 在鼠标处开一张真的可以打字
- `PermissionGuideTests`：权限引导条的纯逻辑——每个隐私面板要用户做什么、贴在「系统设置」窗口的哪儿、什么时候露面
- `PermissionGuideDemo`：权限引导条的演示。`[accessibility|screen|microphone|speech|automation|files]` 打开「系统设置」的那个面板并贴上引导条（不管开没开都贴，不改任何权限；能拖的两项可以真的拖进列表试）；`snapshot <目录>` 离屏画出各个样子（主程序 `--permission-guide-snapshot <目录>` 同样）
- `AnswerDemo`：回答卡片与 Agent 对话卡片的演示与自检（脚本扮演 Agent；设置 `ANSWER_DEMO_SNAPSHOT_DIR` 写出截图；`ANSWER_DEMO_ONLY=static` 只跑开头那段纯逻辑 / 离屏的检查（「打开」白名单、换轮带卡、「还有 N 张留在上一轮」那一行、输入胶囊上的「＋」「指一处」和带上的东西：两个钮的位置、「＋」里两行、快捷键、正在指、小标签折行长高、各自去掉、带满、发出时取走；小标签的预览：各个小标签的位置、鼠标停上去 / 点一下、留着、换过去、收起、浮窗放哪；「往前 N 轮」几百轮时开合、点开一轮不重建那几百行，点开的那一轮长问题整段折行，收起时的静态图只拍露出来的那一截），不开窗口，用户在用电脑时也能跑）；最后一段「后台接着办」（`ANSWER_DEMO_ONLY=rd` 只跑它）用脚本扮演的 host 驱动真的 `RecordDriver`、外壳和胶囊架：没开着的从页面上点了按钮 → 圆点（藏着、飞过去落地才露出来）在转 → 接上会话发出去 → 做完原地展开精简卡；已经开着的几种；还在接回时不接；接回失败；不接的几种；等你确认；减弱动态效果；更正卡重开后还在
- `RecordDriverTests`：后台接着办里决定做什么的纯逻辑（走哪条路、按钮还能不能交出去、哪份对话的情况变了要发通知、飞行的起点 / 终点 / 时长、交出去的那一轮写回记录后凭记录重放的状态、点按钮另开的一轮不算你开口说了话、页面上那张卡留在了前面几轮也能交出去），不开窗口
- `CardProtocolTests`：AI 卡片协议（解析、流式提取、账本、隐藏消息、卡片以前的几版），视图卡积木的解析，关系图的写法 / 坏输入和十几种形状的排版不变量（节点不重叠不出界、线横平竖直从框边连到框边且不穿节点、标注不压节点也不互相压、分组包住自己的节点且不交叉、同样的输入排出同样的图），量字用假的、不依赖字体；`tapkite://` 按钮（地址分类、登记的先后、结果三态、连点只办一次、撤销、决策卡上的了结、存进记录再放回、凭记录画的一组卡写回记录和两处同步、交回 Agent 的出口）
- `CardGallery`、`ViewCardGallery`：卡片 / 视图卡（含关系图）的截图画廊与自检（画布沙盒不联网；CardGallery 含翻版本）；`ViewCardGallery` 设置 `VIEW_GALLERY_BLOCKS_ONLY=1` 只跑积木和关系图、全程离屏，到画布那段（要在屏幕上开窗口）之前退出；`CardGallery` 设置 `CARD_GALLERY_LINKS_ONLY=1` 只跑 `tapkite://` 按钮那一节（点完一行的几种样子、凭一份构造的对话记录画出一组卡 → 点 → 写回 → 另一处跟着变 → 按记录重画，深色 / 浅色各一张）和日报那几张（清单里超过 4 行的小字折成 3 行、「展开全文 / 收起」，做了的事是带键值的结果卡、不琥珀），全程离屏，之后的那节要把窗口排到屏幕外发鼠标事件
- `ShelfTests`：右上角胶囊架的规矩（`AgentShelfRules`，纯函数、时间直接给）——1 分钟规则和长任务、变淡 / 归档、谁要找你、谁在前、带字的胶囊和「+N」、下一个等你的、点别处、重启放回、跟着人换屏幕、按 / 拖 / 划
- `RouteTests`：接着问还是新开
- `DreamTests`：后台整理（「不用接着办」写了理由就认、在跟的事每天核实和 due.md、找过你的（解析、日报一节、卡片、起点只在查成时挪、设置里关掉）、其它项目里等你定的、做完了没有（缺什么追什么，假会话走一遍：日报没交回不出日报、下一次换后端、补齐了才出）、不认识的命令行工具只许读、对话摘录里的对话 id 和还没收尾的事、事项文件的解析 / 四段的读写往返 / 旧格式「背景」的兼容和迁移 / 只改一段 / 前后差 / 索引 / git、收尾时补写丢的段和接着聊的对话、命令分类和权限自动答、核实的预算、运行说明的三类动作、跨天的记账（判断要有依据、只出现一次、「不用了」及其撤销、照上次写的、只有字面线索的先不列）、这一轮做什么、周一的周报（四段、结果从哪到哪）、`daily.json` 的新字段（今天的关键变化、一句关键的话）和漏了 / 写成空话时的兜底、日报开头的关键几行（有 / 没有的各种组合）、这一轮整理的两三行和元信息里的明细、日报文档的结构和件数、卡片和文档对得上、内部说法不出现在文档和卡片里、日报的存取和凭记录取卡、整理记录不参与 300 条淘汰、调度和重试、看门狗（假时钟）、开始前的检查（假的）、提示语、新链接、「接着聊这件」（地址、开场话、整理时归回原事项）、今天做了什么（每件四样的解析、兜底不编、空话、按事项分组、对话入口记录在 / 不在）、周报由每件工作汇成（对旧日报的兼容、按事情做的那天归周）、要你接着办的三种按钮怎么判定、接着办发的那句话、接着办之后的记账、无人值守的那一轮不会触发接着办、对话卡片上那几句的把关和兜底（含英文过程话哪儿都不出现）、清单一件一行带序号、记忆的改动（按 git 差异核对：漏的补上、多报的丢掉、空话当没写、从候选升上来、候选一条一行；文档里三样 + 对话链接 + 证据文件，记录在 / 不在；卡片每行的序号、小字和三个按钮；`tapkite://memory/` 的地址；交给账本的依据）、睡过头补跑（开着过夜 / 合盖过夜 / 有对话在跑 / 没网 / 当天补过 / 没到钟点 / 补跑完你正用着电脑时是圆点，纯函数和假时钟的实例各一遍）、收拾（按字数挑、候选里该清的、`tidy.md`、做完数字数和追一句、提示语里有才出现、日报里「收短」那一条和现状不算记忆的改动、问过的候选存进状态、写现状目录算允许的写））；其它项目的进展（`daily.json` 的 projects、TapKite 核对和兜底、交付那句、提示语里有活动才出现和净增上限、日报一节和一张卡、周报汇一周、不许读会话记录、只读查证的命令分类和没勾的项目、预算另加）；最后两节是全流程：十来份构造的对话、两天加一个周一（中间一份从「接着聊这件」开的对话）、三种模型回答，产物写到 `/tmp/tapkite-daily-story/`（每天一个目录：提示语、`run/` 里的摘录和模型交回的 `daily.json`、元信息 `meta.json`、日报文档、卡片原文和排版好的 `cards.json`、对话卡片上那几句 `say.txt`、事项文件，`week/weekly.md` 是周报）；再用造的 Claude Code / Codex 会话和 git 仓库跑一遍其它项目的进展，产物写到 `/tmp/tapkite-agent-sessions/`（提示语有 / 没有这一节各一份、`run/agents.md`、日报、卡片、周报）。不开 Agent 会话、不调模型、不碰 `~/tapkite` 和真的对话记录
- 对话记录里正在跑的一轮（`ConversationLog.stage` → `History.stageTurn`）：回答、tapkite 块、用过的工具边跑边存（最多隔 3 秒一次，末尾一条 `partial` 的助手回答，跑完 / 被插话时换成正式的）。以前要等这一轮结束或被插话才记，重新安装是直接结束进程，跑了几个小时的一轮就整轮没了。插话在记录里记成插话（`ConversationTurn.interject`）：重新打开时不另开一轮（外壳 `replay`、`AICardReplay.rounds` 都认），不然「你打字开的一轮最多带 8 张」，一轮里插过几句话的重开后卡片只剩 8 张；插话后那段回答的原文是累计的，放回时只放新的部分（`AICardReplay.increment`）。旧记录没记插话：按「上一条是回答、和这句同一刻写的、那段回答比前一句话晚 1 秒以上、是用户自己说的」认（`ConversationRecord.interjectionFlags`），重新打开前记到记录上、卡片状态的轮次跟着挪（`adoptInterjections`）。`CardProtocolTests`「一轮里插了话」一节、`WorkspaceTests/HistoryChecks` 里有检查
- 过程块（`AgentProcessBlock`）点开以后排成一条：Agent 过程中说的话整段写出来（旧的淡、最新的亮；长的先露 6 行、点这段看全文），两句话之间的工具调用折成一行「N 步 · 用到的前几样」（`AgentRunLine`），点了在原处展开这一段：只放这一段最后 40 步（`stepPage`，最新的在最下面），更早的收成最上面「前面还有 N 步 · 再看 40 步」，点了往前再放一批、眼前那几步留在原处；这一段比一批长时外壳把最新的一步滚到眼前（`onShowLatest`）；开着时新来的接在后面，多出一整批了才从前面收掉；说的话只放最后 20 句（`messagePage`），更早的收成最上面一行「更早的 N 句话」，点了再放一批、滚动位置跟着挪。思考、计划在最上面，出错 / 权限那几行原样排在当时的位置。在跑时最下面一行是此刻这一步（整段折行）和「这一段 N 步」，标题那行只写「进行中 · 说了几句、做了几步」。默认：在跑问题 / 插话时整块开着（说的话随时看得见），跑完收起；点过的照你点的（`AgentShellRound.processOpen` 是 nil = 没点过）。整轮只有一段、一句话没说时，点开整块就展开那一段。动手前说的话整段记进过程（以前截到 240 字加「…」）；插话下面那行是 Agent 接到插话后说的整段话（到它接着去调工具为止，以前只有第一段、最多 200 字），长的先露 3 行、点开看全文；点开着、那段回复已经是下面那一条里的一段话时，插话那行下面不再重复，那段话上面写一小行「↪ 回你插的话」；工具那一行标题放不下时也能点开看整段标题。子 Agent（Claude Code 的子任务；适配器在更新里带 `_meta.claudeCode.parentToolUseId`）：`ACPToolCalls` 记下每次调用的 parent（后来的更新不再带也照样带着），`AgentEvent.toolCall` 带出来；外壳把子 Agent 里的每一步挂在发起它的那一步下面（`AgentShellRound.subSteps`，子 Agent 里又开的也挂在最外面那一步下面；发起它的那一步没见过的照常当一步），不进 `toolOrder`、不算步数；过程块里那一步下面一行「子任务 · N 步 · 正在：…」，点了在它下面展开（同样一次放 40 步），折起来那一行写「12 步 · 2 个子任务」，在跑时最下面那行下面一小行写子任务在做什么。子 Agent 写的字和思考（同样带那个标记，适配器默认也流过来）不并进主 Agent 的回答和思考，对话记录只记主 Agent 用过的工具。`DreamTests/run-acp.sh` 里有一段喂子 Agent 更新给真的协议解析的检查。开合的淡入淡出只做露在眼前的那一截：几百步的一轮以前一下全放进窗口，点一下开合要卡几秒。`AnswerDemo` 的 static 里有离屏检查（300 步的一段、30 句话、长的话、插话的回复、外壳的默认开合、300 步的子任务），设了 `ANSWER_DEMO_SNAPSHOT_DIR` 会写出 `process_*.png`
- `CardProtocolTests` 里「清单里那一句（gist）」「卡片夹：三栏怎么分」两节：Agent 写的 gist 优先、没写时从卡片上取哪一句；一张卡待在哪一栏、三格的数、各组的行和小字标记、没点过时停在哪一栏、只有一张卡时不摆三格。`AnswerDemo` 的 `ANSWER_DEMO_ONLY=static` 里有一段卡片夹的离屏检查（真的外壳和卡片栏，不开窗口）：等你拍板的自己点开、点一行读、关掉、换栏、撤回 / 办完的去向、阅读区里的按钮照样交回 Agent；设了 `ANSWER_DEMO_SNAPSHOT_DIR` 会写出 `folder_*.png`
- `CardProtocolTests` 里「换轮带卡」一节：你打字开的最多 8 张、留下的几张算得出来，点卡片按钮 / Agent 自己开的全部带过去（用过的、关掉的照旧不带），拿回来的重放到那一轮开头照样带上（从上一轮、从更早的轮），设置页的日报 `AICardReplay.collect` 每一轮还在的都算（被之后到的同标题 / replaces 的卡顶掉的不算），按记录找留在前面几轮的那张（`latest`）
- `CardProtocolTests` 里「照外壳的规矩重放一份记录」一节：三轮、带更正卡的记录（含一轮进行中点了按钮、Agent 回报又更新的那张：照记录出更正卡），`AICardReplay` 取出的卡片 id、先后、状态、轮次；旧记录（没记更正卡）照推、被别的卡 replaces / 撤回标的过时不推；`AnswerDemo` 里拿真的卡片外壳（`AgentCard.replay`，和 Coordinator 同一个入口）重放同一份记录对照 `railModel` 的先后
- `MemoryPageTests`：记忆的来源账本、证据检查和记忆页（证据匹配、目录变化的识别、归属、账本的读写和清理、每轮提交和提交号、撤销一次、后台整理期间不插提交和整理的计数 / 整轮撤销、升级后第一次那批、git 不能用时照常记账、来源的措辞、整理结束时补记依据的对话（只补到整理自己写下的条目）和来源一行下面的依据、旧账本行照读、「看这条记忆」的键认哪一条、交给 Agent 的两句话、项目的现状（`now/`）的识别、提交和记账），记忆目录和 git 仓库都建在临时目录里；设置 `MEMORY_PAGE_SNAPSHOT_DIR` 时把记忆页按几种假数据离屏画成 PNG（不开窗口、不截屏）
- `MCPServerTests`：本地工具服务
- `SpaceGuardTests`：「所有桌面都在」的面板被钉在一个桌面上（程序坞重启后会这样）时补得回来；用私有接口做出这个状态，面板在屏幕外、看不见
- `TaskWatchTests`：条件任务的监视器（按间隔跑、错开、睡醒、筛选通过 / 不通过 / 出错、重复命中、探针坏了退避和修探针、每轮的检查记录），探针和筛选都是假的，用假时钟
- `TaskTests`：定时 / 条件任务的底座（下一次触发时间、调度、总开关、清单存取与 git、按任务分开的运行记录和检查记录、探针输出、无人值守的提示语和权限档、收尾的标记、只等一次的条件、结果放进哪份对话（接着 / 换新的规则、带给 Agent 的前情、对话开着或正忙、记录被删）），没跑成之后那条链（重试、修任务的提示语和收尾、汇报卡和两个按钮（含报给卡片的结果）、需要处理之后只记不扰、手动 / 用户停的、重启接着重试、有对话在跑就等、总开关），清单建在临时目录里，对话记录和后端会话用假的
- `AgentSessionsTests`：其它项目的进展怎么摘（Claude Code 的人话和各种不是人话的、每轮只留最后一段回复、截短的规矩、断在半路；Codex 三种格式和子任务；只看 projects/<目录>/ 这一层；不算的；项目根和 worktree；TapKite 只跑 git rev-parse、超时；可以查证的标几个、写明目录；摘录的预算；读到哪接着读；时间到了用已经读到的；设置；一个造出来的几百 MB 大文件的速度），全用临时目录里造的会话文件和 git 仓库
- `AgentSessionsProbe`：拿本机真的 `~/.claude/projects`、`~/.codex/sessions` 跑一遍摘录，默认只打印统计（文件数、按原因不算的、项目数和每个项目的轮数 / 字数（用序号不用名字）、读了多少、用时、摘录多少字）；`--print-content` 才打印内容
- [DailyPageTests](../Tests/DailyPageTests/README.md) 生成真实格式的样本，覆盖段落、事项、项目、来源、报告跳转和追问。
- [TasksPageTests](../Tests/TasksPageTests/README.md) 验证自动任务清单、详情、上次结果、暂停、缺失会话和失败恢复。
- `TaskToolTests`：说一句话建任务的工具（参数校验与换算、只等一次、确认卡上只有做什么 / 什么时候、确认前不落盘也不运行脚本、点了建才试跑、跑通直接提交、试跑失败不建、同意过的卡改好脚本再提不用再问、拒绝 / 等不及、列出 / 停用 / 启用 / 修改 / 删除），清单和草稿建在临时目录里
- `ACPTests --model-defaults` 只跑不联网的：模型偏好，和协议消息、配置项、工具调用合并、输出清理这些纯规则。Codex 执行默认使用 `gpt-6.3-astra` 和 `high`，快速判断和改写仍使用最新 Luna 和 `low`。手动指定的模型和推理强度优先。
- `ACPTests` 不带参数时会真实调用改写后端（需要本机已登录 Codex / Claude Code）。开头几项不联网（输出清理、AI 模式解析、适配器退出、插话打断 Claude 写到一半的工具调用）。参数 `steer` 只测 Claude 写命令写到一半时插话（那一行先写「正在写命令」，插话后拿掉、不留转圈也不变成失败）
- `ACPDirectProbe`：真实调用自带 ACP 的命令行和 Pi（`./build/acp-direct-probe agy|kimi|dsh|pi`，在仓库根目录跑）
- `PiBridgeTests`：Pi 转换脚本的自检，用假的 pi，不联网（`node Tests/PiBridgeTests/run.mjs`）
- `CardLiveTests`、`MCPLiveProbe`、`RouteLiveProbe`：拿本机真的 Agent 验证卡片说明、画布预检工具、接着问的判断

```bash
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACP*.swift Sources/AIAgentSelector.swift \
  Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol*.swift Sources/AgentRouter.swift Sources/AgentMemory.swift \
  Tests/ACPTests/main.swift -o build/acp-tests && ./build/acp-tests --model-defaults
```

## 日志与诊断

- 运行日志：`~/Library/Logs/TapKite/app.log`，记录每次触摸、手势、识别、路由和执行
- 实验日志：`~/Library/Logs/TapKite/diagnostics.log`
- 开发调试通道：执行 `defaults write app.tapkite.mac debugHooks -bool true` 后，可以通过分布式通知 `app.tapkite.debug` 驱动以下命令：
  - `status`：输出当前状态
  - `rejoinspaces`：把「所有桌面都在」的窗口重新设一遍（程序坞重启后自动做的那件事）
  - `windows`：导出窗口扫描细节
  - `parse`：只解析不执行
  - `text`：执行文字指令
  - `sys`：单独测试系统动作
  - `termline`：读取终端光标行
  - `hidprobe`：启动 HID 探针
- 对话记录：`~/Library/Application Support/TapKite/History`（后台整理的那份不参与 300 条的淘汰，另外最多留 400 份）
- 其它项目的进展：每个会话文件读到哪在 `~/tapkite/.tapkite/agent-sessions.json`（只是加速，删了就从头读）；读了多少、不算的按原因、摘录多少字在日报 `.json` 的 `notes`（「其它项目：筛出 …」那行）；交给整理的摘录在本轮临时目录的 `agents.md`（权限 `0600`），本轮收尾时移除；设置存在 TapKite 的偏好设置 `agentSessions` 里
- 后台整理：日志里「后台整理：…」几行（开始、拦下的动作、日报写到哪、为什么没做成）；状态（水位线、跨天的记账、当天的尝试）在 `~/tapkite/.tapkite/dream-state.json`（不在记忆仓库里）；日报 `~/tapkite/daily/<日期>.md` + `.json`（同一天第二份 `<日期>-2`；`.json` 的 `notes` 是完整的运行明细：哪件是照上次写的 / 按记录列的、模型漏了什么、TapKite 补了什么，文档里只印 `brief` 那两三行），周报 `~/tapkite/weekly/<年>-W<周>.md` + `.json`；事项 `~/tapkite/matters/`（`git log` 里每次整理一次提交）；打开日报时写的网页在 `~/tapkite/.tapkite/view/`；这一轮交给 Agent 的材料在当前用户临时目录的 `tapkite-dream-<时间>-<UUID>/`（权限 `0700`）
- 项目的现状：`~/tapkite/memory/now/<项目档案同名>.md`（在记忆仓库里，`git log -- now/` 看得到每次改写）；后台整理这一轮挑了哪几份收短在临时目录的 `tidy.md`，收得怎么样在日报 `.json` 的 `notes` 里「收拾：…」几行
- 记忆的来源账本：`~/tapkite/memory/.tapkite/sources.jsonl`（一行一处改动：哪条记忆、新增 / 改动 / 删除、什么时候、哪次对话、哪次提交），日志里每次记账一行「记忆来源：…」；记忆仓库的 `git log` 里每轮对话的改动各一次提交，信息末尾 `[对话 <记录 id 前 8 位>]`
