#!/bin/bash
# 仓库根目录执行 /bin/bash Tests/LogPrivacyTests/run.sh。
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$PWD/build/native14/history33"
mkdir -p "$out"
t="$(mktemp -d "$out/logs.XXXXXXXX")"
mkdir -p "$t/home" "$t/off" "$t/tmp"
cat Sources/Core.swift Tests/LogPrivacyTests/Core.inc > "$t/Core.swift"
cat Sources/ACPClient.swift Tests/LogPrivacyTests/main.swift > "$t/main.swift"
profile='(version 1)(allow default)(deny network*)(deny device-microphone)'
isolated() {
    local home="$1" rules="$2"
    shift 2
    env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$home" CFFIXED_USER_HOME="$home" \
        TMPDIR="$t/tmp/" CLANG_MODULE_CACHE_PATH="$out/modules" \
        /usr/bin/sandbox-exec -p "$rules" "$@"
}
exe="$t/$(basename "$t")"
# 编译器已在上面的系统沙盒中，避免 SDK 宏插件再次嵌套 sandbox-exec。
isolated "$t/home" "$profile" /usr/bin/swiftc -Xfrontend -disable-sandbox -swift-version 5 -target arm64-apple-macos14.0 -j 4 \
    "$t/Core.swift" Sources/AgentRouter.swift Sources/AICardModel.swift Sources/AIViewSpec.swift \
    Sources/AICardProtocol.swift Sources/AgentMemory.swift "$t/main.swift" -o "$exe"
rules="$profile(deny process-exec)(allow process-exec (literal \"$exe\"))"
isolated "$t/off" "$rules" "$exe" --off -keepHistory NO 2>"$t/terminal.txt"
isolated "$t/home" "$rules" "$exe" 2>>"$t/terminal.txt"
if grep -q 'HIDDEN_' "$t/terminal.txt"; then echo "FAIL 终端泄露正文"; exit 1; fi
for token in VISIBLE_INITIAL_APP VISIBLE_INITIAL_DIAG QUEUED_APP QUEUED_DIAG VISIBLE_ERROR VISIBLE_RESUMED_APP VISIBLE_RESUMED_DIAG; do
    grep -q "$token" "$t/terminal.txt" || { echo "FAIL 终端缺少 $token"; exit 1; }
done
echo "PASS 终端重定向 ($t)"
