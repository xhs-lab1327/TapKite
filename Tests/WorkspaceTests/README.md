# 离线复验主窗口

在 Apple 芯片 Mac 上登录图形桌面，从仓库根目录运行。需要 macOS 14 或更高版本、本机 Swift 编译器和 macOS SDK，以及 Git、codesign、plutil 和 sandbox-exec。无需安装或启动 TapKite，也无需 AI 服务、麦克风权限或已有的构建目录。

~~~zsh
Tests/WorkspaceTests/with-fixtures.sh
~~~

脚本打印本轮新建的 `build/workspace-tests.随机后缀` 目录。正常结束时，`screens/light/` 下有概览、日报、记忆和自动任务四张 PNG，分别为 `home`、`daily`、`memory` 和 `tasks`。标准窗口为 1060 × 680 pt，PNG 像素尺寸取决于屏幕缩放。概览中的最近对话时间以运行时刻为基准，复跑时会变化。

## 选取外观和页面

下面的命令分别以标准深色窗口和小尺寸浅色窗口查看周报与记录。最后一个参数可指定输出目录，目录已存在时会停止。再次运行可改用新名称或省略该参数。

~~~zsh
TAPKITE_WORKSPACE_MODES="dark small-light" TAPKITE_WORKSPACE_PAGES="weekly records" \
  Tests/WorkspaceTests/with-fixtures.sh build/workspace-review
~~~

- `TAPKITE_WORKSPACE_MODES` 用空格分隔，可选 `light`、`dark`、`small-light`、`small-dark`。小窗口为 880 × 600 pt。
- `TAPKITE_WORKSPACE_PAGES` 用空格分隔普通页面名，例如 `matter project weekly records guide typing lookup`。显式设为空字符串可截取全部普通页面。完整名称见[整窗测试入口](main.swift)的 `render`。
- 用 `TAPKITE_WORKSPACE_PAGES="records voice dialog record-pill"` 对照记录列表、详情和续聊胶囊。胶囊从同一份样例记录取发起应用，单独放到离屏窗口，不连接 AI 服务。列表里的桌面指令没有来源应用，时间前应留空。
- 专项场景请单独选择一个名称。`trial` 生成[建 / 改任务的确认卡和「正在试跑」](TaskCards.swift)，`interaction` 在标准尺寸执行[窗内点击与按键](Interaction.swift)，`edges` 覆盖[边界状态](Edges.swift)。`scope` 逐项操作欢迎页的整理范围、来源及开关。`service-trace` 记录服务状态和窗口重试过程。`service-controls` 检查前后台权限、任务启停和失败后的服务入口。`trial` 还会从未登录、无工具和取消检查一路走到恢复草稿。默认四张图不含这些专项。

## 日志与排查

| 文件 | 核对内容 |
| --- | --- |
| `DailyPageTests.log` | [事项、日报、周报及关联对话](../DailyPageTests/README.md)的专项断言与导出 |
| `MemoryPageTests.log` | [记忆、证据、技能与来源对话](../MemoryPageTests/README.md)的专项断言与导出 |
| `TasksPageTests.log` | [自动任务、运行记录及结果对话](../TasksPageTests/README.md)的专项断言与导出 |
| `WorkspaceTests.log` | 启动与导航、服务和会话边界、报告及历史文件、确认卡、记录、概览与搜索 |
| `Screenshots.log` | 再跑整窗断言，列出载入的样例数量、截图名称与像素尺寸。两轮重复的断言只计一次 |

整窗测试会模拟登录项被拒绝及[记录文件被替换](HistoryChecks.swift)，所以日志可能出现「登录项设置失败」「记录未写入」等提示。通过时，两份整窗日志末行均为 `WorkspaceTests 已通过数/总数`，两数相同。断言失败会标注 `FAIL`。

编译、断言或截图失败会返回非零状态。脚本在终端提示对应日志，三组专项测试的编译日志另有 `-build.log` 后缀。若无法取得窗口图像，请先核对本机是否有可用的图形登录会话。

## 隔离范围

[入口脚本](with-fixtures.sh)每次重新编译三个专项测试，由它们生成并读回虚构数据。记忆和任务共用一份临时对话目录。两轮[整窗运行](run.sh)各自复制样例，单独创建测试应用、随机的程序标识和临时用户目录，避免不同进程通过系统偏好服务共用同一个设置域。第二轮仅复用第一轮刚编译的整窗程序，结束后清理临时程序和样例。

测试使用独立的 HOME、偏好和 Git 配置，通过 sandbox-exec 阻止测试进程主动建立外部 IP 连接和访问麦克风。主程序启动段不参与编译。窗口使用模拟的权限、输入和项目数据，只获取本次测试窗口的图像。结果不能证明真实系统授权、麦克风、随航硬件或在线服务可用。

## 复核服务状态

从仓库根目录运行以下命令。录制只读取本次离屏测试窗口的图像，点击也只投递到该窗口。程序不会运行真实的 AI 后端，检查、登录、安装与预热均由本机替身返回。编码另需 Python 3、FFmpeg 和 ffprobe。

~~~zsh
mkdir -p build
trace=$(mktemp -d "$PWD/build/service-trace-XXXXXXXX")
TAPKITE_WORKSPACE_BUILD="$trace/bin" TAPKITE_WORKSPACE_SNAPSHOTS="$trace/screens" \
  TAPKITE_WORKSPACE_PAGES=service-trace TAPKITE_WORKSPACE_MODES=light Tests/WorkspaceTests/run.sh &&
  python3 Tests/WorkspaceTests/encode-service.py "$trace/screens/light"
~~~

`events.json` 记录窗口状态、动作、回调计数和帧时间，`service.mp4` 与 `service-pts.json` 对应编码结果和时序校验。视频中的缺少组件与既有安装预热是两个独立场景。前者要用户明确准备，后者启动失败时只有点「重新检查」才重试。核查[练习的输入事件](../PracticeTests/README.md)可以复验启动失败时的空格、回车、右键及恢复后的新一次按住。

整理权限另有[本地协议测试](../DreamTests/run-acp.sh)。在仓库根目录执行 `/bin/bash Tests/DreamTests/run-acp.sh`。它把新建与接回、读写请求及撤回后的迟到消息送入生产解析器，查看协议答复。只验证提交给 TapKite 的授权请求。

## 运行专项检查

在仓库根目录运行以下命令。

~~~zsh
TAPKITE_WORKSPACE_PAGES="service-controls" TAPKITE_WORKSPACE_MODES="light dark small-light small-dark" \
  Tests/WorkspaceTests/with-fixtures.sh
TAPKITE_WORKSPACE_PAGES="trial interaction" TAPKITE_WORKSPACE_MODES="light dark" \
  Tests/WorkspaceTests/with-fixtures.sh
/bin/bash Tests/MCPServerTests/run-discovery.sh
/bin/bash Tests/DreamTests/run-acp.sh
/bin/bash Tests/LogPrivacyTests/run.sh
~~~

[目录测试](../MCPServerTests/main.swift)仅启动进程本身的临时回环服务。测试工具为空实现，检查工具缺失、会话隔离、发现后撤回、重连后更换路径和重新发现。测试不会向模型发问。整理协议测试使用文件模拟适配器消息，检查后台权限模式、条件筛选、缺少依赖、工具发现和回放。日志测试使用临时偏好和临时目录检查记录开关、异步队列、错误片段和终端输出。完整的 VoiceOver 操作、系统授权和在线服务需在实际使用环境下单独验证。

### 任务草稿与工具发现

`trial` 默认把连接替身的等待上限缩短为 1.5 秒。可用临时目录另跑一次与应用相同的 90 秒。先等待超时，再送达一个工具齐备的成功回调，检查草稿是否原样保留、旧连接是否回收、发送次数是否仍为零。`TAPKITE_WORKSPACE_VERBOSE=1` 会写出每条离线断言的结果。

```sh
out="$(mktemp -d)"
TAPKITE_WORKSPACE_REAL_DEADLINE=1 TAPKITE_WORKSPACE_VERBOSE=1 \
  TAPKITE_WORKSPACE_BUILD="$out/bin" TAPKITE_WORKSPACE_SNAPSHOTS="$out/screens" \
  TAPKITE_WORKSPACE_PAGES=trial TAPKITE_WORKSPACE_MODES=light Tests/WorkspaceTests/run.sh
Tests/MCPServerTests/run-discovery.sh
```

后一个命令只在本机回环地址使用虚构工具。发送大于连接缓冲的目录，客户端在收到成功响应的开头后关闭，确认未完整写出的目录不能放行。随后用同一测试会话完整读取重试。不会执行任何工具。

## Dock 图标与主窗口

在有图形会话的 Mac 上运行 `TAPKITE_WORKSPACE_DOCK=1 TAPKITE_WORKSPACE_VERBOSE=1 Tests/WorkspaceTests/run.sh`。独立测试应用会短暂显示并最小化自己的窗口，检查后台、开窗、最小化、恢复、关闭和立即重开时的激活策略。默认离屏测试不执行这组操作。
