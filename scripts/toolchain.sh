# 检查这台机器能不能构建，并选好 SDK。由 build.sh（zsh）和 scripts/test.sh（bash）引用，两种 shell 都要能跑。
# 通过后设好 SDKROOT，之后的 swiftc / xcrun swiftc 都用它。自己设过 SDKROOT 时照用，不再挑。
#
# 只装命令行工具时要绕开一个问题：macOS 27 SDK 里 SwiftUI 的 @State 是宏，展开它的插件（libSwiftUIMacros）只随 Xcode 提供，
# 命令行工具里没有，会报 plugin for module 'SwiftUIMacros' not found。命令行工具 27 同时带着 macOS 26 的 SDK，那里 @State 还不是宏，改用它。

TAPKITE_MIN_SDK=26   # 源码用到 macOS 26 的 NSGlassEffectView；运行时最低仍是 macOS 14

toolchain_fail() { printf '✗ %s\n' "$1" >&2; exit 1; }

# 这个 SDK 能不能编 SwiftUI：$1 主版本号，$2 SDK 所在的平台目录（命令行工具没有，为空），$3 开发者目录
sdk_can_build_swiftui() {
  [ "$1" -lt 27 ] && return 0
  [ -n "$2" ] && [ -f "$2/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ] && return 0
  [ -f "$3/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]
}

prepare_toolchain() {
  local dev sdk major platform

  # 用 sysctl 而不用 uname：终端在 Rosetta 下运行时 uname 会报 x86_64
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] ||
    toolchain_fail "TapKite 只支持 Apple 芯片的 Mac，这台是 Intel 芯片，构建不了。"

  # 没装命令行工具时 /usr/bin/swiftc 也在（只是个入口），所以不能靠它判断
  dev="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
  [ -n "$dev" ] || toolchain_fail "没有找到 Xcode 命令行工具。运行 xcode-select --install，装好后再试。"
  xcrun --find swiftc >/dev/null 2>&1 || toolchain_fail "找不到 Swift 编译器（当前用的是 ${dev}）：
  $(xcrun --find swiftc 2>&1 | head -1)
  装了 Xcode 的话先打开一次、同意许可；要改用命令行工具，运行 sudo xcode-select -s /Library/Developer/CommandLineTools"

  if [ -z "${SDKROOT:-}" ]; then
    sdk="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
    major="${sdk%%.*}"
    [ "${major:-0}" -ge "$TAPKITE_MIN_SDK" ] || toolchain_fail "需要 macOS $TAPKITE_MIN_SDK 或更新的 SDK，现在的是 ${sdk:-未知}（${dev}）。
  在「系统设置 → 通用 → 软件更新」里更新命令行工具，或安装新版 Xcode。"
    platform="$(xcrun --sdk macosx --show-sdk-platform-path 2>/dev/null || true)"   # 命令行工具没有平台目录，这条会失败
    if sdk_can_build_swiftui "$major" "$platform" "$dev"; then
      SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
    elif [ -d "$dev/SDKs/MacOSX26.sdk" ]; then
      SDKROOT="$dev/SDKs/MacOSX26.sdk"
      echo "▸ 命令行工具里的 macOS $sdk SDK 缺 SwiftUI 的宏插件，改用同一份工具里的 macOS 26 SDK"
    else
      toolchain_fail "命令行工具里的 macOS $sdk SDK 编不了 SwiftUI（缺宏插件），也没有 macOS 26 的 SDK 可以替代。
  安装 Xcode，再运行 sudo xcode-select -s /Applications/Xcode.app；或者更新命令行工具。"
    fi
  fi
  export SDKROOT
}
