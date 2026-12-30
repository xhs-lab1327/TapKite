#!/bin/bash
# 对话卡片里不开窗口的那部分检查（ANSWER_DEMO_ONLY=static），自动测试用。完整的演示要开窗口，见 main.swift 开头。
set -euo pipefail
cd "$(dirname "$0")/../.."
t="$(mktemp -d /private/tmp/TapKiteAnswer.XXXXXXXX)"
trap 'rm -rf "$t"' EXIT
mkdir "$t/home" "$t/tmp"
# Agent 开头的都是对话卡片的（下面这几个会牵出会话和记忆，不要）；新拆出来的文件自动算进来
sources=(Sources/Answer*.swift Sources/AICardProtocol*.swift Sources/AICanvas*.swift Sources/AICardView*.swift)
for f in Sources/Agent*.swift; do
  case "$(basename "$f" .swift)" in AgentMemory|AgentSession*|AgentConversations|AgentAsks|AgentThread|AgentInserter) ;; *) sources+=("$f") ;; esac
done
for f in Core ComposerModel CarryModel CarryPreview AICardModel AIViewSpec AIViewCard AIViewFlow AIViewFlowView DesignSystem \
  RecordConversations RecordDriveRules RecordDriver; do sources+=("Sources/$f.swift"); done
swiftc -Onone -wmo -num-threads 4 -suppress-warnings -swift-version 5 -target arm64-apple-macos14.0 -framework WebKit -framework MapKit \
  "${sources[@]}" Tests/AnswerDemo/main.swift -o "$t/checks"
env -i HOME="$t/home" CFFIXED_USER_HOME="$t/home" TMPDIR="$t/tmp/" PATH=/usr/bin:/bin LANG=en_US.UTF-8 ANSWER_DEMO_ONLY=static \
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny device-microphone)' "$t/checks"
