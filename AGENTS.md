# 给 AI Agent 的开发规则

人看的说明在 [CONTRIBUTING.md](CONTRIBUTING.md)，代码结构在 [docs/development.md](docs/development.md)。这里只写并行开发时不能破的规矩，每条都有脚本查。

## 开工

- 每件事一个分支、一个 worktree，从最新的 `origin/main` 开。仓库不要放在 `/tmp` 下，有两项测试会因为路径失败。
- 先看 `scripts/modules.json`，弄清要改的文件属于哪个模块。同一时间一个模块只给一个 Agent 改；要跨模块的，先说清楚再动手。
- 改动限在这件事里。顺手看到的问题记下来，另开分支。

## 分层

`modules.json` 里层号小的在下面。下层不能用上层的东西，同层模块之间不能新增依赖。

| 层 | 模块 | 放什么 |
|---|---|---|
| 0 | Base | 共享类型、设置、日志、设计常量 |
| 1 | CardModel、Commands、Rules | 纯规则：给输入就有确定的输出，不开窗口、不联网、不看钟 |
| 2 | Agent、Memory、Tasks、Speech、System | 会话、存储、调度、录音、系统接口 |
| 3 | CardUI、Input、Workspace、Onboarding | 界面和手势 |
| 4 | App | `Coordinator`、启动和装配 |

- 业务判断写成第 1 层的纯函数，再从界面调用。界面里只留「怎么画」和「点了叫谁」。
- 下层要叫上层办事时，由下层声明协议或回调，上层在启动时接上。不要从下层写 `Coordinator.shared`。
- 新文件要在 `modules.json` 里归一个模块，不超过 1500 行。已经超过的几个文件只能变短。

## 行为不能悄悄变

- 改了行为就补测试；修 bug 先写一条会失败的测试，再修。
- 重构和改行为分开提交。重构的提交不动断言。
- 已有断言、`Tests/counts.txt`、`modules.json` 里的例外，都是保护。测试没过时先当成代码错了，不要改断言让它过。
- 确实要改行为：在提交说明里单独写一行 `行为变更：原来怎样，现在怎样`，并在 `CHANGELOG.md` 加一行。行为没变、只动测试写法的，写 `测试调整：为什么`。写在做这件事的那个提交里，别人的提交写了不算。没有这一行，CI 不让过。

## 交之前

```bash
scripts/guard.py --against origin/main   # 结构和行为护栏，1 秒
scripts/test.sh --changed                # 改动涉及的测试
./build.sh fast                          # 能编出应用
```

全部测试由 CI 跑。改了手势、语音、界面的，说明哪些没有自动测试、需要人在真机上看什么。
