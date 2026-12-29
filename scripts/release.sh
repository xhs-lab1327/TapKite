#!/bin/bash
# 发一版：在本机打包、签名、公证，传成 GitHub Release 草稿。草稿只有仓库成员看得到，到网页上看过再点公开。
#   scripts/release.sh --check    只检查能不能发（含在本机完整跑一遍鼠标长按测试），不打包、不上传
#   scripts/release.sh            检查、打包、上传草稿
# 版本号取自 Resources/Info.plist，说明取自 CHANGELOG.md 里这一版的那一节。
# 更新信息 appcast.xml 一起传上去：草稿公开以后，装着旧版的 Mac 最迟一天内会查到这一版。
# 第一次用先登记发布用的开发者团队，免得拿错证书：git config tapkite.releaseTeam <Team ID>
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/sparkle.sh
REPO="$UPDATE_REPO"
CHECK=""; [ "${1:-}" = "--check" ] && CHECK=1
[ $# -eq 0 ] || [ -n "$CHECK" ] || { sed -n '2,7p' "$0"; exit 1; }

bad=0
ok()   { echo "✓ $*"; }
no()   { echo "✗ $*"; bad=1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
TAG="v$VERSION"; DMG="build/TapKite-$VERSION.dmg"
SIGN_DIR="$HOME/Library/Application Support/TapKite/Signing"
KC="$SIGN_DIR/tapkite-devid.keychain-db"; PASS="$SIGN_DIR/tapkite-devid.pass"
BUILD_NO=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Resources/Info.plist)
PROFILE="${NOTARY_PROFILE:-tapkite-notary}"
echo "▸ 准备发 $VERSION"

[ -z "$(git status --porcelain)" ] && ok "没有未提交的改动" || no "还有未提交的改动"
[ "$(git branch --show-current)" = main ] && ok "在 main 上" || no "不在 main 上"
git fetch -q origin main --tags
HEAD=$(git rev-parse HEAD)
[ "$HEAD" = "$(git rev-parse origin/main)" ] && ok "和 GitHub 上的 main 一致" || no "和 GitHub 上的 main 不一致，先推送或拉取"

CI=$(gh run list -R "$REPO" --commit "$HEAD" --workflow build.yml --json status,conclusion --jq '.[0] | "\(.status) \(.conclusion)"' 2>/dev/null || true)
[ "$CI" = "completed success" ] && ok "GitHub 上的检查通过了" || no "GitHub 上的检查没通过或还没跑完（${CI:-没有记录}）"

if at=$(git rev-parse -q --verify "refs/tags/$TAG^{commit}"); then
  [ "$at" = "$HEAD" ] && ok "标签 $TAG 就在这次提交上" || no "标签 $TAG 已经在别的提交上，先改版本号"
fi
if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then no "GitHub 上已经有 $TAG 这个 Release"; else ok "$TAG 还没有 Release"; fi

NOTES=$(awk -v v="## $VERSION " 'index($0, v) == 1 {on=1; next} /^## / {on=0} on' CHANGELOG.md)
[ -n "${NOTES//[[:space:]]/}" ] && ok "更新记录里有 $VERSION" || no "CHANGELOG.md 里没有 $VERSION 这一节"

TEAM=$(git config tapkite.releaseTeam || true)
if [ -z "$TEAM" ]; then no "还没登记发布用的团队：git config tapkite.releaseTeam <Team ID>"
elif [ -f "$KC" ] && [ -f "$PASS" ]; then
  security unlock-keychain -p "$(cat "$PASS")" "$KC"
  WHO=$(security find-certificate -a -c "Developer ID Application" "$KC" | sed -n 's/.*"alis"<blob>="\(.*\)"/\1/p')
  WHO=$(grep -F "($TEAM)" <<<"$WHO" || head -1 <<<"$WHO")
  case "$WHO" in *"($TEAM)") ok "签名证书：$WHO" ;; *) no "签名证书是「${WHO:-没找到}」，不是登记的团队 $TEAM" ;; esac
else no "没有 Developer ID 证书：先运行 ./build.sh devid-import"
fi
if security find-generic-password -a "com.apple.gke.notary.tool.saved-creds.$PROFILE" "$KC" >/dev/null 2>&1; then ok "存过公证凭据"
else no "没有公证凭据：先运行 ./build.sh notary-setup"; fi
if ./build.sh update-key >/dev/null 2>&1; then ok "更新密钥和 scripts/sparkle.sh 里的公钥对得上"
else no "更新密钥不对：运行 ./build.sh update-key 看原因"; fi
# 旧版只认 CFBundleVersion 谁大。还没有 Release 时没得比；取不到时不当成没有
if LAST=$(gh api "repos/$REPO/releases/latest" --jq .tag_name 2>&1); then
  PREV=$(curl -fsSL "$UPDATE_FEED" 2>/dev/null | sed -n 's|.*<sparkle:version>\(.*\)</sparkle:version>.*|\1|p' | sort -n | tail -1 || true)
  if [ -z "$PREV" ]; then no "$LAST 的更新信息没取到，没法比构建号"
  elif [ "$BUILD_NO" -gt "$PREV" ]; then ok "构建号 $BUILD_NO 比 $LAST 的 $PREV 大"
  else no "构建号 $BUILD_NO 不比 $LAST 的 $PREV 大，旧版不会更新：改 Info.plist 的 CFBundleVersion"; fi
elif grep -q "HTTP 404" <<<"$LAST"; then ok "第一个 Release，构建号 $BUILD_NO"
else no "没查到线上最新的 Release：$LAST"; fi

[ "$bad" = 0 ] || { echo "✗ 上面打叉的弄好再发，这次什么都没做"; exit 1; }
# GitHub 的机器会停顿，鼠标长按的计时检查在那边可能跳过：发布前在本机完整跑一遍，一项都不跳
env -u TAPKITE_TEST_SKIP_STALLED scripts/test.sh PointerPressTests || { echo "✗ 鼠标长按的测试在本机没过，这次什么都没做"; exit 1; }
[ -z "$CHECK" ] || { echo "✓ 可以发"; exit 0; }

./build.sh dmg
[ -f "$DMG" ] || { echo "✗ 没有打出 $DMG"; exit 1; }
codesign -dv "$DMG" 2>&1 | grep -q "TeamIdentifier=$TEAM" || { echo "✗ 安装包的签名不是团队 $TEAM"; exit 1; }
xcrun stapler validate -q "$DMG" || { echo "✗ 安装包没有公证票据"; exit 1; }
[ "$(git rev-parse HEAD)" = "$HEAD" ] && [ -z "$(git status --porcelain)" ] || { echo "✗ 打包期间代码变了，重新来一次"; exit 1; }

[ "$(/usr/libexec/PlistBuddy -c "Print :SUFeedURL" build/TapKite.app/Contents/Info.plist 2>/dev/null)" = "$UPDATE_FEED" ] ||
  { echo "✗ 安装包里没带自动更新"; exit 1; }

# 更新信息：只写这一版，用更新密钥签名。安装包地址指向这一版的 Release
CAST="build/appcast"; rm -rf "$CAST"; mkdir -p "$CAST"
cp "$DMG" "$CAST/"; printf '%s\n' "$NOTES" > "$CAST/TapKite-$VERSION.md"
security find-generic-password -a "$UPDATE_KEY_ITEM" -s "$UPDATE_KEY_ITEM" -w "$KC" |
  "$SPARKLE_DIR/generate_appcast" --ed-key-file - --embed-release-notes --maximum-deltas 0 \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" --link "https://github.com/$REPO" "$CAST"
for want in "<sparkle:version>$BUILD_NO</sparkle:version>" "releases/download/$TAG/TapKite-$VERSION.dmg" 'sparkle:edSignature="' "sparkle-signatures:"; do
  grep -qF "$want" "$CAST/appcast.xml" || { echo "✗ 更新信息不对，缺 $want"; exit 1; }
done

(cd build && shasum -a 256 "TapKite-$VERSION.dmg" > "TapKite-$VERSION.dmg.sha256")
printf '%s\n' "$NOTES" > "build/release-notes.md"
gh release create "$TAG" "$DMG" "$DMG.sha256" "$CAST/appcast.xml" -R "$REPO" --draft --target "$HEAD" --title "TapKite $VERSION" --notes-file build/release-notes.md
echo "✓ 草稿传好了，看过再公开"
