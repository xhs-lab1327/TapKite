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
# Retain complete methods, including nested callbacks. The discarded parts
# implement real screen capture, card windows, global key taps and actions.
# methods <TypeName>: the type lives in Sources/<TypeName>.swift.
methods() {
    awk -v type="$1" '
        $0 ~ "^final class " type "[:< ]" { inside = 1 }
        !inside { next }
        /^}/ { exit }   # The type ends before unrelated helpers with names such as route().
        /^    var aiTypingSwitch:/ { keep = 1 }
        /^    @discardableResult/ { annotation = $0 }
        /^    (private )?(static )?func / {
            keep = /func (touchLayerAIBegan|touchLayerLongPressEnded|aiServiceChanged|cancelGlobalInput|beginDictation|submitComposer|startComposerVoice|stopComposerVoice|leaveSessionForComposer|showAITyping|switchAIToTyping|aiJoin|join|returnClickPoint|beginExternalDictation|clickPoint|endExternalDictation|finishDictation|handleAI|followUpListening|beginFollowUpVoice|endFollowUpVoice|cancelFollowUpVoice|detachFollowUp|deliverFollowUp|acceptsFollowUp|route|touchLayerLongPressCancelled|startWatchdog|finishListening|execute|handleKey|drop|escapePressed|cancelByUser|invalidateSession|cancelSession|fail|readyAIService|processNote|holdRecognized|dropPending|aiGestureCleared|aiNotStarted|beginNoteVoice|switchToTyping|finalText|stopListening|aiProcessing|beginProcessing|aiFinished|adopt|commandRunning|commandEnded|released|movedAway)\(/
            if (keep && annotation) print annotation
            annotation = ""
        }
        keep { print }
        /^    }/ || /^    (private )?(static )?func .*}$/ { keep = 0 }
    ' "Sources/$1.swift"
}
# type_with_methods <TypeName>: the type up to its first method (state, init, nested types), then the retained methods.
type_with_methods() {
    sed -n "/^final class $1[:< ]/,\$p" "Sources/$1.swift" | sed -E '/^    (private )?(static )?func /,$d'
    methods "$1"
    echo '}'
}
{
    sed -n '/^struct VoiceTrigger:/,/^}/p' Sources/Core.swift
    sed '/^    \/\/ MARK: 输入源/,$d' Sources/ExternalVoice.swift
    echo '}'
    # Whole files: nothing in them touches the screen, a window or the keyboard except through the doubles.
    cat Sources/VoiceRules.swift Sources/VoiceAPI.swift Sources/VoiceSessionHost.swift Sources/AIGestureSession.swift Sources/AskDispatch.swift
    type_with_methods EscKeyWatch
    type_with_methods VoiceSession
    sed -n '/^protocol ComposerSessionHost/,/^}/p' Sources/ComposerSession.swift
    type_with_methods ComposerSession
    type_with_methods Coordinator
    sed -n '/^extension Coordinator: /,/^}/p' Sources/Coordinator.swift
    sed -n '/^enum FollowUpVoiceEvent/,/^}/p' Sources/ConversationAPI.swift
    echo 'final class AgentConversations {'
    echo '    let asks = AgentAsks()'
    grep '^    private(set) var agentCards:' Sources/AgentConversations.swift
    methods AgentConversations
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
