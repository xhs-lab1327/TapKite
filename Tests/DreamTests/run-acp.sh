#!/bin/bash
# 仅编译整理所需的 ACP 和模型声明，在独立目录里把本地消息交给真实协议解析器。
# 从仓库根目录执行 /bin/bash Tests/DreamTests/run-acp.sh，不使用会启动真实后端的 ACPTests 入口。
set -euo pipefail
cd "$(dirname "$0")/../.."
t="$(mktemp -d /private/tmp/tapkite-dream-acp.XXXXXXXX)"
trap 'rm -rf "$t"' EXIT
mkdir "$t/home" "$t/tmp"
# 测试以同一份文件末尾的 extension 接入私有协议入口，不改生产 visibility，也不替换解析逻辑。
cat Sources/ACPClient.swift Tests/DreamTests/Protocol/main.swift > "$t/main.swift"
swiftc -j 4 -swift-version 5 -target arm64-apple-macos14.0 -Onone \
    Sources/Core.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
    Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/MemoryEvidence.swift \
    Sources/History.swift Sources/Matters.swift Sources/DreamGuard.swift Sources/DreamReport.swift Sources/MemoryDream.swift \
    Sources/AgentSessions.swift Sources/DreamProjects.swift "$t/main.swift" -o "$t/checks"
# isExecutableFile 也会检查 process-exec。只额外允许临时目录里无任何执行内容的空文件通过检查。
env -i HOME="$t/home" CFFIXED_USER_HOME="$t/home" TMPDIR="$t/tmp/" LANG=en_US.UTF-8 PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /usr/bin/sandbox-exec -p "(version 1)(allow default)(deny network*)(deny device-microphone)(deny process-exec)(allow process-exec (literal \"$t/checks\")(literal \"$t/home/.local/bin/node\"))" "$t/checks"
