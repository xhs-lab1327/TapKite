#!/bin/bash
# 对话卡片里不开窗口的那部分检查（ANSWER_DEMO_ONLY=static），自动测试用。完整的演示要开窗口，见 main.swift 开头。
set -euo pipefail
cd "$(dirname "$0")/../.."
t="$(mktemp -d /private/tmp/TapKiteAnswer.XXXXXXXX)"
trap 'rm -rf "$t"' EXIT
mkdir "$t/home" "$t/tmp"
sources=(); for f in Core AnswerPanel AgentRouter ComposerModel CarryModel CarryPreview AICardModel AIViewSpec AICardProtocol AIViewCard AIViewFlow AIViewFlowView \
  AICanvasSandbox AICardViews AgentCardBlocks AgentRail AgentFolderModel AgentFolder AgentCardShell AgentHandoffState AgentHandoffReducer AgentHandoffStore AgentCard AgentShellMetrics AgentShellRound AgentResizeEdge AgentInsertRules AgentReplyText AgentRoundCarry AgentInsertController AgentCanvasController AgentBlockRepair AgentOpenRules AgentCardOpener AgentDeckRules AgentDeckController AgentLiveUpdates AgentCardNotes AgentCarryPreview AgentCarryBag AgentPermissionCards AgentQuestionEditor AgentCapsuleRules AgentCapsuleController AgentFolderController AgentRailContent AgentProcessContent AgentRoundText AgentShelfStatusRules AgentAttention AgentBlockStage AgentStickyCollapse AgentColumnRules AgentColumnSizer AgentCardDrag AgentCardCommands AgentCardPresses AgentRoundFlow AgentTurnOutput AgentRecordReplay AgentShelf DesignSystem \
  RecordConversations RecordDriveRules RecordDriver; do sources+=("Sources/$f.swift"); done
swiftc -Onone -wmo -num-threads 4 -suppress-warnings -swift-version 5 -target arm64-apple-macos14.0 -framework WebKit -framework MapKit \
  "${sources[@]}" Tests/AnswerDemo/main.swift -o "$t/checks"
env -i HOME="$t/home" CFFIXED_USER_HOME="$t/home" TMPDIR="$t/tmp/" PATH=/usr/bin:/bin LANG=en_US.UTF-8 ANSWER_DEMO_ONLY=static \
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny device-microphone)' "$t/checks"
