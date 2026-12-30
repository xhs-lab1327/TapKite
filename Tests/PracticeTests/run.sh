#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${TAPKITE_PRACTICE_OUT:-build/native14/practice}"
mkdir -p "$out/native" "$out/motion"
out="$(cd "$out" && pwd)"
cp Resources/{TapKiteMenuTemplate.png,TapKiteMenuTemplate@2x.png} "$out/"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -Onone -framework Cocoa -framework SwiftUI -framework AVFoundation -framework Speech -Xfrontend -warn-long-expression-type-checking=500 Sources/DesignSystem.swift Sources/AgentRouter.swift Sources/ComposerModel.swift Sources/CarryModel.swift Sources/ConversationAPI.swift Sources/GestureSettings.swift Sources/Practice*.swift Sources/GestureDemo*.swift Tests/PracticeTests/Doubles.swift Tests/PracticeTests/Render.swift Tests/PracticeTests/Fit.swift Tests/PracticeTests/Recovery.swift Sources/Onboarding*.swift Tests/PracticeTests/main.swift -o "$out/practice-tests"
home="$(mktemp -d "$out/ui-XXXXXXXX")"
mkdir -p "$home/tmp"
# Swift macros need the compiler's own sandbox. Isolate only the test executable.
env -i PATH=/usr/bin:/bin HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$home/tmp" \
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny device-microphone)' \
  "$out/practice-tests" "$out" --test "$@"
