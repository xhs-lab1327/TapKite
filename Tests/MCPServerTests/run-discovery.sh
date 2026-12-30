#!/bin/bash
# 仅在临时沙盒启动本机工具目录服务。不运行模型、脚本或画布。
set -euo pipefail
cd "$(dirname "$0")/../.."
t="$(mktemp -d /private/tmp/TapKiteToolCheck.XXXXXXXX)"
trap 'rm -rf "$t"' EXIT
mkdir "$t/home" "$t/tmp"
swiftc -j 4 -Onone -swift-version 5 -target arm64-apple-macos14.0 \
  -framework Cocoa -framework WebKit -framework MapKit -framework SwiftUI \
  Sources/AICardModel.swift Sources/AICardProtocol*.swift Sources/AIViewSpec.swift Sources/AICardViews.swift Sources/AIViewCard.swift \
  Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift Sources/DesignSystem.swift \
  Sources/TapKiteMCPServer.swift Tests/MCPServerTests/main.swift -o "$t/checks"
env -i HOME="$t/home" CFFIXED_USER_HOME="$t/home" TMPDIR="$t/tmp/" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny device-microphone)(deny network-outbound (remote ip "*:*"))(allow network-outbound (remote ip "localhost:*"))' \
    "$t/checks" --task-discovery
