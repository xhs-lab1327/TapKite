# 条件任务确认与任务工具离线测试

在项目根目录用 zsh 运行。需要 Apple 芯片 Mac、macOS 14 或更高版本和本机 Swift 编译器。本机已有 Git 时，额外检查临时仓库中的提交和文件。程序不会提交当前工作区的改动。

~~~zsh
set -eu
t="$(mktemp -d /private/tmp/tapkite-tools.XXXXXXXX)"
mkdir "$t/home" "$t/temp"
echo "$t"
swiftc -Onone -j 4 -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift \
  Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift \
  Sources/History.swift Sources/TaskStore.swift Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift \
  Sources/TaskRecovery.swift Sources/TaskToolArgs.swift Sources/TaskToolText.swift Sources/TaskTrial.swift Sources/TaskTools.swift Tests/TaskToolTests/main.swift -o "$t/run"
env -i HOME="$t/home" CFFIXED_USER_HOME="$t/home" TMPDIR="$t/temp/" PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 "$t/run"
~~~

将编译选项换为 -O 可复核优化构建。程序末行统计断言数，失败会返回非零退出码。无 Git 的机器会少跑相应断言。

[测试入口](main.swift) 在临时目录内生成任务、清单、脚本与进度。确认卡和「正在试跑」那张卡均由同进程替身驱动。确认卡上没有脚本、没点之前不运行、点了才试跑、跑通直接建好、没通过后同意过的卡不再问，以及没有人看着、拒绝、关卡、等不及、重复点击、上下文变化和脚本变化都覆盖到。真实本机试跑只使用内置离线样例，调用系统 shell、仅返回常量的 AppleScript 和短时的 sleep，全程不需要网络、系统录音、真实 Agent 或运行中的 TapKite。

进程检查读取本次样例自己写下的 PID 和进程组。取消、关闭、超时和组长提前退出后检查其同组子进程已退出，还会等一个不在该组的测试进程自行正常结束。移入废纸篓使用注入的临时目录操作及失败替身，不接触系统废纸篓。此测试不启动调度器或已保存的真实任务。

运行目录由第一段命令打印。请保持环境隔离，勿用实际任务或用户脚本替换样例。
