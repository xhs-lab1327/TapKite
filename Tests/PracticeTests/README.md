# 离线复现设置与语音练习

在 macOS 的图形登录会话中，从仓库根目录复制下方命令到终端。测试使用 Apple Silicon、Swift 5 语言模式、macOS 14 部署目标。需要本机已有 Xcode 或命令行工具、可从终端执行的 Node.js 22 或以上，以及系统的 `sandbox-exec`。图形测试需要 WindowServer，测试面板位于屏幕外。整个流程需约 4 分钟，具体取决于编译速度。

脚本把源码、资源和测试复制到新目录。第一行输出是本次审阅目录的绝对路径。无需打开、安装或退出 TapKite，无需麦克风、语音识别和辅助功能授权，无需 AI 账号。测试不发送系统级输入事件。若缺少依赖或沙箱启动失败，请查看本次目录下 `build/native14/practice` 中的对应日志。

## 一次运行

```bash
bash <<'TAPKITE_OFFLINE'
set -euo pipefail
mkdir -p build/native14/practice
review="$(mktemp -d "$PWD/build/native14/practice/replay-XXXXXXXX")"
printf '%s\n' "$review"
mkdir -p "$review/Tests" "$review/home" "$review/tmp"
cp -R Sources Resources "$review/"
cp -R Tests/PracticeTests Tests/PiBridgeTests Tests/WorkspaceTests "$review/Tests/"
cd "$review"
out="$review/build/native14/practice"
mkdir -p "$out"
unset TAPKITE_WORKSPACE_LIBRARY TAPKITE_WORKSPACE_REPORTS TAPKITE_WORKSPACE_REUSE

# 生产音频状态机、服务准备、本地协议替身和 Pi 桥
Tests/PracticeTests/OfflineSpeech/run.sh > "$out/speech.log" 2>&1
Tests/PracticeTests/OfflineACP/run.sh > "$out/latest-acp.log" 2>&1
env -i PATH="$(dirname "$(command -v node)"):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" \
  HOME="$review/home" CFFIXED_USER_HOME="$review/home" TMPDIR="$review/tmp" \
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny device-microphone)' \
  node Tests/PiBridgeTests/run.mjs > "$out/pi.log" 2>&1
grep '^TOTAL' "$out/speech.log" "$out/latest-acp.log"
grep -c '^✓' "$out/pi.log"
tail -n 1 "$out/pi.log"

# 主窗口的引导、设置和五个练习页
export TAPKITE_WORKSPACE_BUILD="$review/build/settings"
export TAPKITE_WORKSPACE_SNAPSHOTS="$review/settings"
export TAPKITE_WORKSPACE_MODES="light dark small-light small-dark"
export TAPKITE_WORKSPACE_PAGES="home guide touch desktop typing ai permissions general intro grant practice-window practice-desktop practice-typing practice-rewrite practice-summary finish"
Tests/WorkspaceTests/run.sh > "$out/settings.log" 2>&1
tail -n 4 "$out/settings.log"
find "$review/settings" -name '*.png' | wc -l

# 练习组件、真实 AppKit 局部事件、超时和逐帧动画
Tests/PracticeTests/run.sh --render --motion --interaction --hidden --timeout --fit --recovery > "$out/final.log" 2>&1
grep '^TOTAL' "$out/final.log"
printf '整窗截图  %s\n练习截图  %s\n小窗验证  %s\n动效帧    %s\n日志      %s\n' \
  "$review/settings" "$out/native" "$out/fit" "$out/motion" "$out"
TAPKITE_OFFLINE
```

## 查看结果

以下路径相对本次审阅目录。整窗截图按 1060 × 680 点与 880 × 600 点区分。前者保存在 `light` 和 `dark`，后者保存在 `small-light` 和 `small-dark`。

| 观察项 | 推荐文件 |
| --- | --- |
| 设置页中的手势预览、语音输入、AI 助手、权限 | `settings/light/touch.png`、`settings/light/typing.png`、`settings/light/ai.png`、`settings/light/permissions.png` |
| 整窗引导和手势指南 | `settings/light/intro.png`、`settings/light/grant.png`、`settings/dark/guide.png` |
| 五项练习初态 | `settings/light/practice-{window,desktop,typing,rewrite,summary}.png` |
| 小窗欢迎、授权、授权拒绝及结束 | `build/native14/practice/fit/light/{intro,permissions,denied,ready,finish}.png` |
| 结束页缺辅助功能、已开、暂停、两者叠加 | `build/native14/practice/fit/end/small-dark/{missing,granted,paused,paused-missing}.png`，同级可换 `small-light`、`dark` 和 `light` |
| 小窗收音、等待、撤销及失败 | `build/native14/practice/fit/dark/{hold3,waiting3,cancel-after,error,failed}.png` |
| 小窗完成态与连续缩放 | `build/native14/practice/fit/light/done{0,1,2,3,4}.png` 与 `build/native14/practice/fit/sizes/resize.json` |
| 听写、改写和提取待办的结果 | `build/native14/practice/native/light-done{2,3,4}.png` |
| 本机检查、缺组件、准备中与失败后的重试入口 | `build/native14/practice/native/light-local-{check,setup,preparing,failed}.png` |
| 服务启动中与启动失败 | `build/native14/practice/native/{light,dark}-local-{starting,start-failed}.png` |
| 启动失败后的输入、重查与取消 | `build/native14/practice/recovery/{events.json,trace.json,window.json}` 与 `frames/` |
| 试按提示和唯一取消按钮 | `build/native14/practice/native/light-settings-200ms.png`、`build/native14/practice/native/light-cancel-{default,hover,down,after}.png` |
| 正常播放、减弱动态、中断重播及紧凑卡片 | `build/native14/practice/motion/{forward,reduced,interrupt,compact}/` 下的 `frame-*.png` 与 `trace.json` |

## 如何判断

- `settings.log` 最后一行给出整窗检查通过数与总数。当前选取 16 个页面，两种尺寸和两种外观共 64 张整窗截图。界面验证使用产品窗口和预览模型，页面显示的权限与登录状态来自测试配置。
- `--fit` 从 680 到 600 点逐点改变同一窗口高度，验证首屏无滚动偏移、没有超高文档、练习目标与画布匹配且不会自动录音。580 点高度为低于最小窗口的滚动兜底。独立复查可在本次审阅目录中运行 `Tests/PracticeTests/run.sh --fit`。
- 结束页验证用窗口内部点击和回车事件检查主副操作、演示菜单两项入口、暂停优先级和从系统设置返回后留在原页。辅助功能请求、系统设置跳转和授权结果均由测试替身截获或提供，测试不会打开系统设置或触发真实授权弹窗。
- `final.log`、`speech.log`、`latest-acp.log` 的 `TOTAL` 行应显示 `0 failures`。`pi.log` 最后一行应显示“全部通过”。任意必需步骤失败都会中止脚本。
- `--timeout` 会等待实际超时。`--motion` 保存原生帧序列和单调时钟时间戳，覆盖减弱动态。`--interaction` 和 `--hidden` 检查本地按键、点击、取消与重开后清空。
- 本机服务准备的失败、取消和后端删除失败是刻意构造的用例。测试进程只启动临时目录内的协议替身，npm 和 npx 由两个本地脚本替代。断网检查涵盖探测和安装命令的环境一致性、并发取消、缓存命中、禁用工具、请求内容和清理临时子进程。若机器上有全局适配器，测试只在确认将启动隔离替身后才继续。
- 练习页面使用合成识别结果和本地 AI 回包。音频专项测试在禁麦克风和禁网的沙箱里用替身检查真实的启动、取消和重试逻辑。实际听写质量、模型登录与远端数据保留、不同硬件的触控反馈仍需按授权另行验证。

## 单独复现服务启动失败

从仓库根目录执行以下命令。录像编码另需本机已有 Python 3、ffmpeg 和 ffprobe。若已跑过上面的整套检查，可进入那次审阅目录，仅执行最后一条 Python 命令。

```sh
(
  set -eu
  mkdir -p build/native14/practice
  review="$(mktemp -d "$PWD/build/native14/practice/retry-XXXXXXXX")"
  printf '%s\n' "$review/build/native14/practice/recovery"
  mkdir "$review/Tests"
  cp -R Sources Resources "$review/"
  cp -R Tests/PracticeTests "$review/Tests/"
  cd "$review"
  Tests/PracticeTests/run.sh --recovery
  python3 Tests/PracticeTests/verify-recovery.py
)
```

打开输出目录中的 `recovery.md` 查看录像与关键时点。程序只从自己的 880 × 600 点离屏窗口读取原生画面，沙箱禁用网络和麦克风。输入事件只交给本进程，未录制桌面、系统键盘或光标。点击“前往设置重试”触发真实的练习页回调，后续设置重查和语音回调由替身提供，录像始终显示练习页。

在 `events.json` 中，带有 `TestWindow.sendEvent` 的条目表示测试窗口实际收到的输入，`surfaceCount` 为原生视图树中的练习输入视图数。启动中和失败时分别长按空格、回车、鼠标右键，六次都必须超过 0.5 秒且输入视图数为零。服务恢复后仍需主动再按一次才启动语音替身，按 Esc 取消后松手不得发起模型请求。编码脚本对照 `trace.json` 逐帧检查视频时间戳，并把结果写入 `verified.json`。


## 复核标准和小窗动效

下面的命令分别截取两种尺寸的原生轨迹，额外录制每种尺寸 5 次独立播放，并以 1 毫秒步长读取布局。需要装有 Pillow 和 NumPy 的 Python 3。请使用新的空目录，避免前一次录制的帧混入结果。

~~~zsh
mkdir -p build
out="$(mktemp -d "$PWD/build/motion-check.XXXXXXXX")"
TAPKITE_PRACTICE_OUT="$out" Tests/PracticeTests/run.sh --motion --motion-small --motion-repeat
python3 Tests/PracticeTests/compare-motion.py "$out/repeat" --out "$out/arrival.json"
python3 Tests/PracticeTests/measure.py "$out"
python3 Tests/PracticeTests/measure.py --small "$out"
~~~

`--motion-positions` 可以只更新布局浮点序列。`compare-motion.py` 使用随测试归档的网页轨迹 `web-motion.json`，保留原始距终点 0.75 点规则，另对照同一像素网格、95% 和 99% 行程及布局时序。`measure.py` 使用图像测量，保留了原来对 80 毫秒的严格判定，超过会返回非零退出状态。网页浮点边缘对照 1× 原生像素，小窗取整时可能跨越不同的终点判定帧。请保留超差记录，重复测量并逐项核对。

### 独立授权按钮

`Tests/PracticeTests/run.sh --permission-actions` 在两种尺寸和两种主题下，向本进程的引导窗口发送点击和回车事件。麦克风、语音识别和辅助功能均由测试替身提供，不会触发系统权限弹窗。

- 欢迎页只能继续到权限页。检查旧的跳过按钮位置和回车键都无法绕过授权，单项练习可返回原入口。
- 两项语音权限分开请求。拒绝或受限时打开相应的设置入口。只允许一项时不能开始，全部允许后仍需手动进入练习。辅助功能不阻止应用内练习。
- 在结束页撤销语音权限后，应回到权限页，回车不能将引导标记为完成。
