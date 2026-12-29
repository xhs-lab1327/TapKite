#!/bin/bash
# 自动测试：本地和 CI 跑的是同一份。只收不需要图形界面、麦克风、网络、AI 账号和已装应用的测试。
#   scripts/test.sh                 全部跑一遍
#   scripts/test.sh TaskTests …     只跑列出的几项（名字见 --list）
#   scripts/test.sh --list          列出有哪些
# 环境变量：TAPKITE_TEST_JOBS 同时跑几项（默认 4，不超过核数）；TAPKITE_TEST_TIMEOUT 一项最多跑几秒（默认 900）；
#   TAPKITE_TEST_SKIP_STALLED=1 机器停顿时跳过 PointerPressTests 里没过的计时检查并写出来，只给 GitHub 的检查用。
# 日志在 build/tests/<名字>.log。任何一项没过，退出码是 1。
#
# 先把 Sources（除了 main.swift）编成一个库，各项测试再链接它，不用每项各编一遍源码。
# 测试程序在系统沙盒里跑：不能联网、不能用麦克风，主目录和临时目录都是新建的空目录。
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"   # 取真实路径：沙盒规则不认链接
self="$root/scripts/test.sh"
cd "$root"
case "$root/" in /private/tmp/*|/private/var/*)
  echo "✗ 仓库在临时目录里（${root}），LogPrivacy 和 OfflineACP 会因为路径写法不一致而失败。请换个目录再跑。" >&2; exit 1 ;;
esac

# 链接上面那个库的测试：Tests/<名字>/main.swift
LINKED="RouterTests ExecutorTests VoiceTypingTests PointerHitTests PointerPressTests ComposerTests PermissionGuideTests
  RecordDriverTests CardProtocolTests RouteTests DreamTests MemoryPageTests TaskTests TaskToolTests TaskWatchTests
  AgentSessionsTests DailyPageTests TasksPageTests MenuChoiceTests UpdaterTests ACPTests"
# 自己带脚本的测试：要取源码片段和替身一起编，或者用 node 跑
SCRIPTED="DreamProtocol LogPrivacy OfflineCoordinator OfflineSpeech OfflineACP PiBridge"
# 查的是零点几秒里该发生什么。和别的测试抢 CPU 时计时会被拖晚、误报失败，所以等别的都跑完再一项一项跑
TIMED="PointerPressTests DreamProtocol OfflineCoordinator OfflineSpeech"

out="$root/build/tests"
swift=(xcrun swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 -suppress-warnings)

build_library() {
  mkdir -p "$out/lib"
  # SettingsWindow.swift 用到 main.swift 里的 AppController，给个空的
  echo 'final class AppController { static let shared = AppController(); func applyEnabled() {} }' > "$out/lib/AppController.swift"
  local sources=() f
  for f in Sources/*.swift; do [ "$f" = Sources/main.swift ] || sources+=("$f"); done
  "${swift[@]}" -wmo -num-threads "$cores" -parse-as-library -enable-testing -emit-module -emit-library -static \
    -module-name TapKiteSources -emit-module-path "$out/lib/TapKiteSources.swiftmodule" \
    "${sources[@]}" "$out/lib/AppController.swift" -o "$out/lib/libTapKiteSources.a"
}

# 一项测试，输出进日志
run_suite() {
  local name="$1" args=()   # home 不能是 local：退出时的清理还要用
  home="$(mktemp -d /private/tmp/tapkite-test.XXXXXXXX)"
  trap 'rm -rf "$home"' EXIT
  mkdir "$home/tmp"
  local limit=(perl -e 'alarm shift; exec @ARGV or die "$!"' "${TAPKITE_TEST_TIMEOUT:-900}")
  local clean=(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$home/tmp/"
    DEVELOPER_DIR="$(xcode-select -p)" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    TAPKITE_TEST_SKIP_STALLED="${TAPKITE_TEST_SKIP_STALLED:-}"
    sandbox-exec -p '(version 1)(allow default)(deny network*)(deny device-microphone)')
  case "$name" in
    DreamProtocol)      "${limit[@]}" /bin/bash Tests/DreamTests/run-acp.sh ;;
    LogPrivacy)         "${limit[@]}" /bin/bash Tests/LogPrivacyTests/run.sh ;;
    OfflineCoordinator|OfflineSpeech|OfflineACP) "${limit[@]}" /bin/bash "Tests/PracticeTests/$name/run.sh" ;;
    PiBridge)           "${limit[@]}" "${clean[@]}" /usr/bin/env PATH="$(dirname "$(command -v node)"):/usr/bin:/bin" node Tests/PiBridgeTests/run.mjs ;;
    *)
      [ "$name" = ACPTests ] && args=(--model-defaults)   # 不带参数会真的调用 AI 后端
      # 测试文件原本和源码编在一起，没写 import：让编译器替它引入
      "${swift[@]}" -module-name "$name" -I "$out/lib" -L "$out/lib" -lTapKiteSources \
        -Xfrontend -testable-import-module -Xfrontend TapKiteSources "Tests/$name/main.swift" -o "$home/$name"
      "${limit[@]}" "${clean[@]}" "$home/$name" ${args[@]+"${args[@]}"} ;;
  esac
}

if [ "${1:-}" = --one ]; then   # 内部用：由下面的 xargs 调起
  start=$SECONDS tries=1
  # CI 的虚拟机偶尔整个停顿零点几秒，单独跑也躲不开：对时间敏感的几项没过时再试两次，每次都说出来。真坏了三次都会没过
  case " $TIMED " in *" $2 "*) tries=3 ;; esac
  for ((n = 1; n <= tries; n++)); do
    code=0
    (run_suite "$2") > "$out/$2.log" 2>&1 || code=$?
    if [ "$code" = 0 ]; then
      echo "✓ $2（$((SECONDS - start)) 秒$([ "$n" = 1 ] || echo "，第 $n 次才过")）"
      grep "^⏭" "$out/$2.log" | sed 's/^/    /' || true
      exit 0
    fi
    [ "$n" = "$tries" ] || { echo "↻ $2 第 $n 次没过（退出码 ${code}），再试："; { grep -E "✗|❌|Precondition|Fatal" "$out/$2.log" || tail -n 3 "$out/$2.log"; } | head -5 | sed 's/^/    /'; }
  done
  { echo "✗ $2（退出码 ${code}，$((SECONDS - start)) 秒）日志末尾："; tail -n 40 "$out/$2.log" | sed 's/^/    /'; } >&2
  exit 1
fi

suites="$LINKED $SCRIPTED"
[ "${1:-}" = --list ] && { printf '%s\n' $suites; exit 0; }
if [ $# -gt 0 ]; then
  for name in "$@"; do
    case " $(echo $suites) " in *" $name "*) ;; *) echo "✗ 没有这一项：${name}（scripts/test.sh --list 看有哪些）" >&2; exit 2 ;; esac
  done
  suites="$*"
fi
case " $(echo $suites) " in *" PiBridge "*|*" OfflineACP "*)
  command -v node >/dev/null || { echo "✗ PiBridge 和 OfflineACP 要用 Node.js 22 或以上，先装上（或者只跑其他几项）" >&2; exit 1; } ;;
esac

. scripts/toolchain.sh
prepare_toolchain
# 有几份测试脚本直接写 swiftc：让它们也用选好的这一套
PATH="$(dirname "$(xcrun --find swiftc)"):$PATH"; export PATH
cores="$(sysctl -n hw.ncpu)"
jobs="${TAPKITE_TEST_JOBS:-4}"
[ "$jobs" -le "$cores" ] || jobs="$cores"
[ "$cores" -le 6 ] || cores=6

mkdir -p "$out"
rm -f "$out"/*.log
for name in $suites; do
  case " $(echo $LINKED) " in *" $name "*)
    echo "▸ 编译源码（不含 main.swift）…"
    build_library
    break ;;
  esac
done
together="" alone=""
for name in $suites; do
  case " $TIMED " in *" $name "*) alone="$alone $name" ;; *) together="$together $name" ;; esac
done
# $1 同时跑几项，后面是名字。没有名字时什么也不做
run_all() {
  local at_once="$1"; shift
  [ $# -gt 0 ] || return 0
  printf '%s\n' "$@" | xargs -P "$at_once" -n 1 /bin/bash "$self" --one
}
echo "▸ 跑 $(echo $suites | wc -w | tr -d ' ') 项测试，同时 $jobs 项；对时间敏感的最后单独跑"
failed=0
run_all "$jobs" $together || failed=1
run_all 1 $alone || failed=1
if [ "$failed" = 0 ]; then
  echo "✓ 全部通过"
else
  echo "✗ 有测试没过，完整日志在 build/tests/" >&2
  exit 1
fi
