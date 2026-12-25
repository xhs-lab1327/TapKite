# 参与贡献

这是一个人维护的项目，回复可能不快。报问题、提建议、发改动都欢迎。改动比较大时，先开个 issue 说一下想法，免得白做。

**In English:** Bug reports and pull requests are welcome in English. Build with `./build.sh` (Apple silicon, Xcode or its command line tools with the macOS 26 SDK or later, no third-party libraries) and test with `scripts/test.sh`. For larger changes, please open an issue first. Logs contain what you said and window titles, so review them before posting. Report security problems privately, see [SECURITY.md](SECURITY.md). Contributions are licensed under Apache-2.0.

## 构建

需要 Apple 芯片的 Mac 和带 macOS 26 以上 SDK 的 Xcode 或命令行工具，没有第三方库。编出来的应用在 macOS 14 以上运行。

```bash
./build.sh            # 构建 build/TapKite.app
./build.sh run        # 构建并（重新）启动
./build.sh install    # 安装到 ~/Applications 并启动
./build.sh fast       # 不做优化，编译快很多，适合边改边试
```

`run` 和 `install` 会重启正在用的 TapKite，它手上的 AI 任务也会中断。

代码结构、签名和调试方法见[开发指南](docs/development.md)，实现原理见[原理与技术细节](docs/how-it-works.md)。

## 测试

```bash
scripts/test.sh              # 全部跑一遍
scripts/test.sh TaskTests    # 只跑某几项
scripts/test.sh --list       # 列出有哪些
```

它在系统沙盒里跑，不联网、不用麦克风、不调用 AI，也不碰你的真实数据。`PiBridge` 和 `OfflineACP` 两项要装 Node.js 22 以上。日志在 `build/tests/`。推送到 `main` 和提 PR 时，CI 会构建应用并跑同一份测试。

`Tests/` 里没列进去的要打开窗口，或者需要真实的 AI 账号，手动跑，见[开发指南的「测试」一节](docs/development.md#测试)。手势、语音和界面的改动，自动测试覆盖不全，请在真机上试一下。

## 报告问题

用 issue 里的「问题反馈」表单，写清：

- 怎么操作的、预期怎样、实际怎样，能不能稳定重现
- TapKite 版本（「设置 → 通用」底部）和 macOS 版本
- 用什么按的：触控板、鼠标、随航手指或 Apple Pencil
- 和 AI 有关的，写上用的是哪个后端

安全问题不要发在 issue 里，见 [SECURITY.md](SECURITY.md)。

### 附上日志

日志在 `~/Library/Logs/TapKite/`，`app.log` 是运行日志，`diagnostics.log` 是诊断细节。按住 ⌥ 点菜单栏图标，也能看到「打开日志」。

**日志不能直接贴出来。** 里面会有：

- 你说过的话（识别出的原文）和字条的开头
- 应用名、窗口标题、对话和卡片的标题
- Agent 执行的命令、文件路径，以及 AI 程序输出的报错

选中的文字和屏幕内容一般只记字数，但不能保证完全没有。所以请这样做：

1. 重现一次问题，记下时间。每行开头是时分秒，没有日期，最新的在文件末尾。
2. 只复制那前后的几十行，不要上传整个文件。
3. 看一遍，把私人内容换成「……」，尤其是「」里的字、路径和网址。

能用编造的内容重现最好。关闭了「保存语音与对话记录」时不会写日志，要先打开再重现。

请不要附上 `~/Library/Application Support/TapKite` 或工作区（默认 `~/tapkite`）里的文件，那里是对话、记忆和日报的全文。

## 提交改动

- 一个 PR 只做一件事，说清为什么改、怎么验证的。
- 改了行为就补上对应的测试，用户看得见的变化在 [CHANGELOG.md](CHANGELOG.md) 里加一行。
- 测试数据和截图用编造的内容。

## 许可

项目采用 [Apache License 2.0](LICENSE)。你提交的改动也按这份许可授权。
