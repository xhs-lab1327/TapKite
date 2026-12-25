#!/bin/bash
# 从仓库根目录运行 Tests/WorkspaceTests/run.sh。原生截屏通过 TAPKITE_WORKSPACE_SNAPSHOTS 启用。
# 只编译主程序的声明部分，不启动全局手势、Agent、MCP、调度器或后台整理。
set -euo pipefail
cd "$(dirname "$0")/../.."
work="${TAPKITE_WORKSPACE_BUILD:-build/workspace-tests}"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
temp="$(mktemp -d "${TMPDIR:-/tmp}/TapKiteWorkspaceChecks.XXXXXX")"
trap 'rm -rf "$temp"' EXIT
if [[ "${TAPKITE_WORKSPACE_REUSE:-0}" != 1 || ! -x "$work/checks" ]]; then
    sed '/^let cliArgs = /,$d' Sources/main.swift > "$work/main.swift"
    grep -q 'final class AppController' "$work/main.swift"
    cat Tests/WorkspaceTests/Boundaries.swift Tests/WorkspaceTests/TaskCards.swift Tests/WorkspaceTests/HistoryChecks.swift Tests/WorkspaceTests/Edges.swift Tests/WorkspaceTests/Interaction.swift Tests/WorkspaceTests/ServiceTrace.swift Tests/WorkspaceTests/main.swift >> "$work/main.swift"
    # 多人同时调整 UI 时，不要让后来的代码改变本轮已在编译的那份输入。
    mkdir -p "$temp/Sources"
    files=()
    for file in Sources/*.swift; do
        if [[ "$file" != Sources/main.swift ]]; then
            cp "$file" "$temp/$file"
            files+=("$temp/$file")
        fi
    done
    swiftc -Onone -whole-module-optimization -swift-version 5 -target arm64-apple-macos14.0 \
        -framework Cocoa -framework Speech -framework AVFoundation -framework SwiftUI -framework IOKit -framework Carbon \
        "${files[@]}" "$work/main.swift" -o "$work/checks"
fi
mkdir -p "$temp/home" "$temp/data" "$temp/tmp"
# 使用产品的图标和版本号；独立测试标识及进程名避免接触已安装版的设置与系统权限。
bundle="$temp/WorkspaceChecks.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp "$work/checks" "$bundle/MacOS/WorkspaceChecks"
cp Resources/{AppIcon.icns,TapKiteMenuTemplate.png,TapKiteMenuTemplate@2x.png} "$bundle/Resources/"
cp Resources/Info.plist "$bundle/Info.plist"
# 多个取图程序会同时模拟首次启动。即使 HOME 不同，cfprefsd 也可能共享同名应用域。
export TAPKITE_CHECK_ID="org.example.tapkite.WorkspaceChecks.$(uuidgen)"
plutil -replace CFBundleIdentifier -string "$TAPKITE_CHECK_ID" "$bundle/Info.plist"
plutil -replace CFBundleExecutable -string WorkspaceChecks "$bundle/Info.plist"
codesign --force --sign - "$temp/WorkspaceChecks.app"
if [[ -n "${TAPKITE_WORKSPACE_LIBRARY:-}" ]]; then
    cp -R "$TAPKITE_WORKSPACE_LIBRARY/." "$temp/data/"
fi
if [[ -n "${TAPKITE_WORKSPACE_REPORTS:-}" ]]; then
    for dir in matters daily weekly; do cp -R "$TAPKITE_WORKSPACE_REPORTS/$dir" "$temp/data/"; done
    mkdir -p "$temp/data/history/conversations"
    cp "$TAPKITE_WORKSPACE_REPORTS"/extra/History/conversations/*.json "$temp/data/history/conversations/"
fi
export HOME="$temp/home" CFFIXED_USER_HOME="$temp/home" TAPKITE_CHECK_ROOT="$temp/data" TMPDIR="$temp/tmp"
if [[ -x /usr/bin/sandbox-exec ]]; then
    /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network-outbound (remote ip "*:*")) (deny device-microphone)' "$bundle/MacOS/WorkspaceChecks"
else
    "$bundle/MacOS/WorkspaceChecks"
fi
