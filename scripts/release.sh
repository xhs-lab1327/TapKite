#!/bin/bash
# 发一版：在本机打包、签名、公证，传成 GitHub Release 草稿。草稿只有仓库成员看得到，到网页上看过再点公开。
#   scripts/release.sh --check    只检查能不能发，不打包、不上传
#   scripts/release.sh            检查、打包、上传草稿
# 版本号取自 Resources/Info.plist，说明取自 CHANGELOG.md 里这一版的那一节。
# 第一次用先登记发布用的开发者团队，免得拿错证书：git config tapkite.releaseTeam <Team ID>
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="xhs-lab1327/TapKite"
CHECK=""; [ "${1:-}" = "--check" ] && CHECK=1
[ $# -eq 0 ] || [ -n "$CHECK" ] || { sed -n '2,6p' "$0"; exit 1; }

bad=0
ok()   { echo "✓ $*"; }
no()   { echo "✗ $*"; bad=1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
TAG="v$VERSION"; DMG="build/TapKite-$VERSION.dmg"
SIGN_DIR="$HOME/Library/Application Support/TapKite/Signing"
KC="$SIGN_DIR/tapkite-devid.keychain-db"; PASS="$SIGN_DIR/tapkite-devid.pass"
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

[ "$bad" = 0 ] || { echo "✗ 上面打叉的弄好再发，这次什么都没做"; exit 1; }
[ -z "$CHECK" ] || { echo "✓ 可以发"; exit 0; }

./build.sh dmg
[ -f "$DMG" ] || { echo "✗ 没有打出 $DMG"; exit 1; }
codesign -dv "$DMG" 2>&1 | grep -q "TeamIdentifier=$TEAM" || { echo "✗ 安装包的签名不是团队 $TEAM"; exit 1; }
xcrun stapler validate -q "$DMG" || { echo "✗ 安装包没有公证票据"; exit 1; }
[ "$(git rev-parse HEAD)" = "$HEAD" ] && [ -z "$(git status --porcelain)" ] || { echo "✗ 打包期间代码变了，重新来一次"; exit 1; }

(cd build && shasum -a 256 "TapKite-$VERSION.dmg" > "TapKite-$VERSION.dmg.sha256")
printf '%s\n' "$NOTES" > "build/release-notes.md"
gh release create "$TAG" "$DMG" "$DMG.sha256" -R "$REPO" --draft --target "$HEAD" --title "TapKite $VERSION" --notes-file build/release-notes.md
echo "✓ 草稿传好了，看过再公开"
