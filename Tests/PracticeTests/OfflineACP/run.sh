#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
testdir="Tests/PracticeTests/OfflineACP"
out="$PWD/build/native14/practice"
mkdir -p "$out"
base="$(mktemp -d "$out/isolated-XXXXXXXX")"
mkdir -p "$base/.local/bin" "$base/tmp"
modules="$base/.npm/_npx/offline/node_modules"
fixture() {
  local folder="$modules/@agentclientprotocol/$1"
  mkdir -p "$folder" "$modules/$3"
  printf '{"bin":"adapter.cjs","version":"%s"}' "$2" > "$folder/package.json"
  cp "$testdir/adapter.cjs" "$folder/adapter.cjs"
  printf '{}' > "$modules/$3/package.json"
}
fixture codex-acp 2.6.0 @openai/codex
fixture claude-agent-acp 0.107.0 @anthropic-ai/claude-agent-sdk
ln -s "$(command -v node)" "$base/.local/bin/node"
printf '{"type":"commonjs"}' > "$base/.local/bin/package.json"
cp "$testdir/prepare.cjs" "$base/.local/bin/npx"
cp "$testdir/prepare.cjs" "$base/.local/bin/npm"
chmod 755 "$base/.local/bin/npx" "$base/.local/bin/npm"
cp "$testdir/adapter.cjs" "$base/.local/bin/pi.cjs"
printf '%s\n' '#!/bin/sh' 'if [ "$1" = --version ]; then echo 0.19.3; exit; fi' 'exec node "$HOME/.local/bin/pi.cjs" "$@"' > "$base/.local/bin/pi"
chmod 755 "$base/.local/bin/pi"
for name in codex claude phi; do
  printf '%s\n' '#!/bin/sh' 'test "$1" = --version || exit 2' 'echo "test-cli 0.177.3"' > "$base/.local/bin/$name"
  chmod 755 "$base/.local/bin/$name"
done
cat Sources/ACPClient.swift "$testdir/Preflight.inc" > "$base/ACPClient.swift"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -Onone "$base/ACPClient.swift" \
  Sources/AgentRouter.swift Sources/AICardModel.swift Sources/AIViewSpec.swift \
  Sources/AICardProtocol.swift Sources/AgentMemory.swift "$testdir/Environment.swift" \
  "$testdir/main.swift" -o "$base/practice-offline-acp"
cold="$base/cold"
mkdir -p "$cold/tmp" "$cold/.local/bin"
mkdir -m 700 "$cold/private npm cache"
cp -R "$base/.npm/_npx" "$cold/private npm cache/"
printf '%s\n' '//example.invalid/:_authToken=ignored-test-fixture' "cache = $cold/private npm cache" > "$cold/.npmrc"
for phase in cold restart; do
  env -i HOME="$cold" CFFIXED_USER_HOME="$cold" TMPDIR="$cold/tmp" \
    TAPKITE_PRACTICE_SANDBOX="$cold" TAPKITE_TEST_CACHE="$phase" \
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny process-exec)(allow process-exec (literal "'"$base"'/practice-offline-acp"))' "$base/practice-offline-acp"
done
# In addition to refusing to launch anything except our protocol peers, strip
# all env credentials, redirect Foundation's home, and deny network by sandbox.
env -i PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" HOME="$base" \
  CFFIXED_USER_HOME="$base" TMPDIR="$base/tmp" npm_config_cache="$base/.npm" npm_config_offline=true \
  CODEX_PATH="$base/.local/bin/codex" CLAUDE_CODE_EXECUTABLE="$base/.local/bin/claude" \
  TAPKITE_PI_BRIDGE="$PWD/Resources/pi-acp-bridge.mjs" TAPKITE_PRACTICE_SANDBOX="$base" \
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)(deny process-exec (regex #"/(npm|npx)$"))(allow process-exec (literal "'"$base"'/.local/bin/npx") (literal "'"$base"'/.local/bin/npm"))' "$base/practice-offline-acp"
