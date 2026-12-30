# 给 AI Agent 的开发规则

架构：模块化单体，先按功能分（Feature-first），功能里面用 Clean Architecture，复杂界面用单向数据流（State / Action / Reducer / Effect）。
人看的说明在 [CONTRIBUTING.md](CONTRIBUTING.md)。下面只写和标准做法不同的地方，都由 `scripts/guard.py` 检查。

```
App                 启动、跨功能接线
Features/<功能>     Presentation、Application、Domain、Infrastructure，用到哪层建哪层
Shared              两个以上功能都在用的小东西
```

正在迁移，源码大多还平铺在 `Sources/`，每个文件属于哪个功能看 `scripts/modules.json`。

## 差异

1. 功能之间只用对方的公开接口 `<功能>API.swift`，不碰内部，不成环。功能不能找 App，要的东西由 App 启动时传进来（`AppWiring.swift`，接一样就在 `WiringTests` 加一条）。
2. Domain 和 Reducer 是纯函数：不 import 界面库，不取 `.shared`、`Date()`、`UserDefaults`。
3. 单向数据流只用于交互复杂的界面，不引入第三方库。一份状态只有一处能改；异步的 Effect 要能取消。
4. 不做完整 DDD。
5. 旧依赖、单例调用、超过 1500 行的文件都登记在 `modules.json` 里，只许减少。

## 并行

- 一件事一个分支、一个 worktree，从最新的 `origin/main` 开，不要放在 `/tmp` 下。一个功能同一时间只给一个 Agent 改。
- 重构和改行为分开提交。迁移状态时一次迁一份，迁完当场删旧的。
- 改了行为就补测试；修 bug 先写一条会失败的测试。测试没过先当成代码错了，不要改断言让它过。
- 删改已有测试、调低 `Tests/counts.txt`、放宽 `modules.json`，要在做这件事的那个提交里单独写一行 `行为变更：原来怎样，现在怎样`；行为没变就写 `测试调整：为什么` 或 `护栏调整：为什么`。
- 有意改了界面：跑 `scripts/test.sh UIBaseline --update` 更新界面基准，和界面改动放同一个提交，说明里单独写一行 `界面调整：改了什么`。没打算改界面而 `UIBaseline` 没过，就把界面改回去，不要更新基准。

## 交之前

```bash
scripts/guard.py --against origin/main   # 护栏，1 秒
scripts/test.sh --changed                # 改动涉及的测试
./build.sh fast                          # 能编出应用
```

全部测试由 CI 跑。改了手势、语音、界面的，写明哪些要人在真机上看。
