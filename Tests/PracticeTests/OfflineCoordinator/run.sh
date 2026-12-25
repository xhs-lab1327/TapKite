#!/bin/bash
# Compile the production voice methods against local doubles only. In particular,
# no app bootstrap, event tap, CGEventSource, input source API or screen probe.
set -euo pipefail
cd "$(dirname "$0")/../../.."
testdir=Tests/PracticeTests/OfflineCoordinator
out="${TAPKITE_PRACTICE_OUT:-build/native14/practice}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tmp="$(mktemp -d "$out/coordinator-XXXXXXXX")"
mkdir -p "$tmp/home" "$tmp/tmp"
{
    sed -n '/^struct VoiceTrigger:/,/^}/p' Sources/Core.swift
    sed '/^    \/\/ MARK: 输入源/,$d' Sources/ExternalVoice.swift
    echo '}'
    sed '/^    func setup(/,$d' Sources/Coordinator.swift
    # Retain complete methods, including nested callbacks. The discarded parts
    # implement real screen capture, card windows, global key taps and actions.
    awk '
        /^}/ { exit }   # Coordinator ends before unrelated helpers with names such as route().
        /^    private var (agentCards|followUpCard|heldHint):/ { print }
        /^    private var aiTypingSwitch:/ { keep = 1 }
        /^    @discardableResult/ { annotation = $0 }
        /^    (private )?(static )?func / {
            keep = /func (touchLayerAIBegan|touchLayerLongPressEnded|aiServiceChanged|cancelAIGesture|clearAIGesture|validAIGesture|checkAIMicrophone|cancelGlobalInput|beginDictation|submitComposer|startComposerVoice|stopComposerVoice|leaveSessionForComposer|showAITyping|switchAIToTyping|aiJoin|join|returnClickPoint|beginExternalDictation|clickPoint|endExternalDictation|finishDictation|handleAI|followUpListening|beginFollowUpVoice|endFollowUpVoice|cancelFollowUpVoice|detachFollowUp|deliverFollowUp|route|touchLayerLongPressCancelled|startWatchdog|finishListening|execute|handleKey|cancelByUser|invalidateSession|cancelSession|fail)\(/
            if (keep && annotation) print annotation
            annotation = ""
        }
        keep { print }
        /^    }/ { keep = 0 }
    ' Sources/Coordinator.swift
    echo '}'
    echo 'import Combine'
    echo 'final class OfflineApp {'
    sed -n '/^    private var serviceWatch:/p; /^    private var updatingGestures/p' Sources/main.swift
    sed -n '/^    private func syncGlobalGestures(/,/^    }/p' Sources/main.swift
    echo '    func poll() { syncGlobalGestures() }'
    echo '    init(_ prefs: OfflineService) {'
    sed -n '/^        Coordinator.shared.currentAIService =/,/\.sink {/p; /^        TouchLayer.shared.onAccessRevoked =/,/^        }/p' Sources/main.swift
    echo '    }'
    echo '}'
    cat "$testdir/main.inc"
} > "$tmp/main.swift"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -Onone "$testdir/Doubles.swift" "$tmp/main.swift" -o "$tmp/checks"
env -i HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home" TMPDIR="$tmp/tmp" \
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny device-microphone)' "$tmp/checks"
