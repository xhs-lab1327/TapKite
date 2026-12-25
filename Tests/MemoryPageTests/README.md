# 复验记忆页、来源和撤销

在 Apple Silicon Mac 上，从仓库根目录运行。需要 macOS 14 或更高版本、Swift 编译器、本地 Git 和可用的图形会话。测试用临时目录存放模拟记忆、证据、技能、来源账本与本地 Git 历史，无需启动 TapKite 或配置 AI 服务。

```zsh
mkdir -p build
swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework SwiftUI \
  Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
  Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/MemoryEvidence.swift Sources/MemorySources.swift \
  Sources/History.swift Sources/Matters.swift Sources/DreamGuard.swift Sources/DreamReport.swift Sources/MemoryDream.swift \
  Sources/AgentSessions.swift Sources/DreamProjects.swift Sources/DesignSystem.swift Sources/MarkdownText.swift Sources/MemoryPage.swift \
  Tests/MemoryPageTests/main.swift -o build/memory-page-tests &&
  build/memory-page-tests
```

## 输出原生截图和可读回的样例

下面两项可以各自启用。若已在同一个终端按[自动任务测试](../TasksPageTests/README.md)创建样例，沿用已有的 `sample`。每轮重跑使用新目录，避免与上次的文件冲突。

```zsh
sample=${sample:-$(mktemp -d "$PWD/build/library-sample-XXXXXX")}
TAPKITE_LIBRARY_FIXTURE_DIR="$sample" MEMORY_PAGE_SNAPSHOT_DIR="$sample/screens" build/memory-page-tests
echo "$sample"
```

- `MEMORY_PAGE_SNAPSHOT_DIR` 生成 45 张 `memory-*.png`。覆盖浅色和深色、确认与候选、缺证、长文、筛选、来源、历史、技能草稿、日报跳转、自动整理弹层及保存反馈。标准内容区为 858 × 680 pt，另含窄窗与加高图。
- `TAPKITE_LIBRARY_FIXTURE_DIR` 生成 `memory/`、`skills/` 和 `history/conversations/`。读回时核对 5 条已确认、2 条候选、1 份技能草稿、5 条含证据的记忆和 4 份来源对话。两套测试共用对话目录，每套执行一次即可。

全选时本轮通过 529 项断言，包含分类顺序、组内顺序、数量和叠加筛选。未开启截图或导出时，相关断言会跳过。任一断言失败都会返回非零退出码。

## 重点回归

- 同名条目删除后重建，当前来源、最早日期和发给 AI 的提示只取能关联到本次条目的证据。候选晋升、技能采用和旧历史分别核对。
- 索引、候选、草稿、技能、证据和来源读取拒绝越界链接。删除前再次核对索引行及原文字节。模拟文件变化、重复行、写索引或移除失败，核实原件保留、回滚和撤销。
- 补证与来源查找在预览和确认时分别核实所引用的对话文件或目录。多份记录不完整时改为查找来源，验证失败时不沿用旧路径。
- 记录保存关闭时，已开启的自动整理显示暂停。计划时间仍能修改，点保存后入口同步时刻。恢复记录保存、手动运行、关闭两项偏好、已有上次整理时间分别核对。
- 本页搜索和日报跳转覆盖快照尚未就绪、目标已移除和技能选择。截图由离屏 `NSHostingView` 输出，无法单独证明主窗口快捷键、真实鼠标焦点及 AI 请求结果。
