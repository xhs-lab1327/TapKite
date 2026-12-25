# 事项、日报、周报和项目范围离线测试

在项目根目录用 zsh 运行。需要 Apple 芯片 Mac、macOS 14 或更高版本和本机 Swift 编译器。输出图片与交互测试还需要可用的图形登录会话。

~~~zsh
set -eu
t="$(mktemp -d /private/tmp/tapkite-daily.XXXXXXXX)"
mkdir "$t/home" "$t/temp"
echo "$t"
swiftc -j 4 -Onone -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework SwiftUI -framework WebKit -framework MapKit \
  Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
  Sources/AIViewSpec.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift \
  Sources/AICardViews.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/MemoryEvidence.swift Sources/History.swift \
  Sources/Matters.swift Sources/DreamGuard.swift Sources/DreamReport.swift Sources/MemoryDream.swift Sources/AgentSessions.swift Sources/DreamProjects.swift \
  Sources/RecordConversations.swift Sources/DesignSystem.swift Sources/MarkdownText.swift Sources/Daily*.swift \
  Tests/DailyPageTests/main.swift -o "$t/run"
function run_daily_test {
    env -i HOME="$t/home" CFFIXED_USER_HOME="$t/home" TMPDIR="$t/temp/" PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 "$@" "$t/run"
}
run_daily_test
~~~

要复查原生截图、交互和供整窗加载的虚构样例，在同一个 zsh 会话继续执行。每次使用未创建或空的输出目录。

~~~zsh
run_daily_test DAILY_PAGE_INTERACTION_DIR="$t/interact" DAILY_PAGE_SNAPSHOT_DIR="$t/after"
run_daily_test DAILY_PAGE_INTERACTION_DIR="$t/interact-dark" DAILY_PAGE_INTERACTION_DARK=1 DAILY_PAGE_EXPORT_SAMPLE_DIR="$t/sample"
~~~

| 目录 | 内容 |
| --- | --- |
| after | 亮暗外观、窄窗、长文、按钮态、缺少记录、空状态与项目范围设置的原生 PNG |
| interact 与 interact-dark | 站内跳转、标题选择、滚动恢复、焦点、听写与草稿等逐步截图和 trace.csv |
| interact/compact 与 interact-dark/compact | 714 × 600 点小窗双列键盘切换、底部滚动渐隐与返回的原生截图和时间戳 |
| sample | 可挂载到隔离测试程序的 AgentMemory 根目录，模拟对话在 extra/History |

每次程序在末行统计断言数。指定 DAILY_PAGE_SCENES 可只画逗号分隔的场景，场景名见 [测试入口](main.swift)。核心、亮色与深色运行复用了相同断言，不能直接相加。

测试将 AgentMemory 指向自己的临时目录，注入项目发现、语音和 Agent 响应。原生视图以离屏 NSHostingView 和不激活的透明面板运行。不打开真实对话，不使用实际项目文件、系统录音或在线模型。交互截图覆盖本进程控件和导航状态，未验证系统级 VoiceOver 朗读与真实麦克风授权。

交互测试在开窗前观察主显示器 0.3 秒，并打印刷新次数。没有显示器或没有刷新回调时，只在本次离屏交互窗口启用“减少动态效果”，跳转和位置恢复仍按相同断言核对。此时 trace.csv 能证明滚动起点与终点，无法证明动画中间帧。其他静态截图和系统设置不受影响。

“概览刷新在途时打开刚生成的日报”用两次真实文件枚举和两个放行信号控制顺序。检查旧清单不会抢走新目标、补读后仍选中指定日期，并且只把实际打开的日报标为已读。
