#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
testdir="Tests/PracticeTests/OfflineSpeech"
out="${TAPKITE_PRACTICE_OUT:-build/native14/practice}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
tmp="$(mktemp -d "$out/audio-XXXXXXXX")"
cat Sources/SpeechEngine.swift "$testdir/main.inc" > "$tmp/main.swift"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -Onone "$testdir/Doubles.swift" "$tmp/main.swift" -o "$tmp/offline-speech"
env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" TMPDIR="$tmp" /usr/bin/sandbox-exec \
  -p '(version 1)(allow default)(deny network*)(deny device-microphone)' "$tmp/offline-speech"
