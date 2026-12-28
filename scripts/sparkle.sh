# 自动更新用的 Sparkle：版本、更新信息的地址、验证更新包的公钥都在这里。由 build.sh 和 release.sh 用 . 引入（zsh、bash 都行）。
# 只有正式打的包（./build.sh dmg）带它。
SPARKLE_VERSION="2.11.1"
SPARKLE_SHA256="d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98"
SPARKLE_DIR="$HOME/Library/Caches/TapKite/sparkle/$SPARKLE_VERSION"
UPDATE_REPO="xhs-lab1327/TapKite"
UPDATE_FEED="https://github.com/$UPDATE_REPO/releases/latest/download/appcast.xml"
UPDATE_PUBLIC_KEY="W7PElZAVkVkJi0mmGHS2PazD2DvK9R1lh6+/u73dvPI="
UPDATE_KEY_ITEM="tapkite-update-key"   # 私钥存在 Developer ID 专用钥匙串里的名字

# 准备好 $SPARKLE_DIR：没有就下载，核对过校验和才解开
prepare_sparkle() {
  [ -d "$SPARKLE_DIR/Sparkle.framework" ] && return 0
  local tmp
  tmp=$(mktemp -d)
  echo "▸ 下载 Sparkle $SPARKLE_VERSION（仅首次）…"
  if curl -fsSL -o "$tmp/sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" &&
     echo "$SPARKLE_SHA256  $tmp/sparkle.tar.xz" | shasum -a 256 -c - >/dev/null 2>&1; then
    mkdir "$tmp/x" "$tmp/keep"
    tar -xJf "$tmp/sparkle.tar.xz" -C "$tmp/x"
    mv "$tmp/x/Sparkle.framework" "$tmp/x/LICENSE" "$tmp/x/bin/generate_appcast" "$tmp/keep/"
    mkdir -p "$(dirname "$SPARKLE_DIR")"; rm -rf "$SPARKLE_DIR"; mv "$tmp/keep" "$SPARKLE_DIR"
    rm -rf "$tmp"; return 0
  fi
  rm -rf "$tmp"
  echo "✗ Sparkle 没下载成，或者校验和对不上" >&2; return 1
}
