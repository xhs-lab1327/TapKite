# 复验自动任务页和任务移除

在 Apple Silicon Mac 上，从仓库根目录运行。需要 macOS 14 或更高版本、Swift 编译器和可用的图形会话。测试通过临时目录和模拟时钟创建任务、运行记录与结果对话，无需启动 TapKite 或配置 AI 服务。

```zsh
mkdir -p build
swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework SwiftUI \
  Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
  Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/History.swift Sources/TaskStore.swift \
  Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift Sources/TaskRecovery.swift Sources/DesignSystem.swift \
  Sources/TasksDisplay.swift Sources/TasksPageRecords.swift Sources/TaskDetailView.swift Sources/TasksPage.swift Tests/TasksPageTests/main.swift -o build/tasks-page-tests &&
  build/tasks-page-tests
```

## 输出原生截图和可读回的样例

下面两项可以各自启用。若已在同一个终端按[记忆页测试](../MemoryPageTests/README.md)创建样例，沿用已有的 `sample`。每轮重跑使用新目录，避免与上次的文件冲突。

```zsh
sample=${sample:-$(mktemp -d "$PWD/build/library-sample-XXXXXX")}
TAPKITE_LIBRARY_FIXTURE_DIR="$sample" TASKS_PAGE_SNAPSHOT_DIR="$sample/screens" build/tasks-page-tests
echo "$sample"
```

- `TASKS_PAGE_SNAPSHOT_DIR` 生成 40 张 `tasks-*.png`。覆盖浅色和深色、列表、详情、结果展开、暂停、未保留对话、运行中、条件任务、异常与重试。标准内容区为 858 × 680 pt，另含长文、窄窗与加高图。
- `TAPKITE_LIBRARY_FIXTURE_DIR` 生成 `tasks/` 和 `history/conversations/`。读回时核对 1 项任务、运行记录所指的 UUID 和同一次运行对应的原对话。两套测试共用对话目录，每套执行一次即可。

未开启截图或导出时，相关断言会跳过。任一断言失败都会返回非零退出码。离屏 `NSHostingView` 生成截图，主窗口输入面板、实际鼠标点击和系统废纸篓需另行验证。

任务设置中的内置整理会区分自动整理关闭、因记录保存关闭而暂停，以及当前仍在手动整理。检查列表说明和悬停提示均不会在暂停时承诺下次时间。

## 移除、恢复和调度

下列存储测试另需本地 Git。故障用例在独立目录模拟移入失败、再次尝试、运行中冲突、排队、条件监视、目录链接和中断恢复。检查启用状态、任务原件、检查及运行记录、独立保存的结果对话。页面中的上次结果另外核对任务 ID、该次对话 ID 与首个回答，缺失时不借用其他轮次。

```zsh
mkdir -p build
swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 \
  Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
  Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/History.swift Sources/TaskStore.swift \
  Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift Sources/TaskRecovery.swift \
  Tests/TaskTests/main.swift -o build/task-store-tests &&
  build/task-store-tests
```
