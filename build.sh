#!/bin/zsh
# TapKite 构建脚本
#   ./build.sh            构建 build/TapKite.app
#   ./build.sh run        构建并（重新）启动
#   ./build.sh install    构建并安装到 ~/Applications 后启动
#   ./build.sh fast       构建时不做优化，编译快很多，适合边改边试（可以和 run、install 一起用）
#   ./build.sh lab        构建触控实验版（同一身份，授权可延续到正式版）
#   ./build.sh lab run    构建并启动触控实验版
#   ./build.sh dmg        构建并打包 build/TapKite-<版本>.dmg（需要 Developer ID；存过公证凭据会顺带公证并钉上票据）
#   ./build.sh devid-import <证书.p12> <密码文件>    把 Developer ID 证书导入本机专用钥匙串（每台机器一次）
#   ./build.sh notary-setup <AuthKey_XXXX.p8> <Key ID> [Issuer ID]    把公证用的 App Store Connect API 密钥存进同一个钥匙串
#                         （团队密钥要带 Issuer ID，个人密钥不带；每台机器一次）
#   ./build.sh update-key [导出 <文件> | 导入 <文件>]    给更新包签名的密钥，也存在同一个钥匙串里。没有就新建，打印公钥
#
# 自动更新（Sparkle，见 scripts/sparkle.sh）只有本机存着更新密钥时才编进 DMG，别人自己打的包不带、不会去查更新。
# 想在开发构建里试，前面加 TAPKITE_UPDATES=1。
#
# 签名身份：导入过 Developer ID 就用它，并开启强化运行时（权限声明见 Resources/TapKite.entitlements）。
# 开发版和 DMG 版的「指定要求」因此一致，辅助功能、麦克风等授权两边通用。没导入时用本地自签名身份。
set -e
cd "${0:A:h}"

die() { echo "✗ $1" >&2; exit 1 }

. scripts/toolchain.sh   # prepare_toolchain：检查机器、选 SDK
. scripts/sparkle.sh     # prepare_sparkle：自动更新用的框架、地址和公钥

APP_NAME="TapKite"
BUILD="build"
# 打包、签名放在 iCloud 不同步的目录：项目在同步中的「桌面」时，文件提供者会立即给新建的 .app 加上 FinderInfo 等扩展属性，
# codesign 直接拒签（resource fork, Finder information, or similar detritus not allowed）。签好后再复制一份到 build/
APP_STAGE="$HOME/Library/Caches/TapKite/build"
APP="$APP_STAGE/$APP_NAME.app"
SIGN_NAME="TapKite Local Signing"
SIGN_DIR="$HOME/Library/Application Support/TapKite/Signing"
KC="$SIGN_DIR/tapkite-signing.keychain-db"
KC_PASS="tapkite-local"
DEVID_KC="$SIGN_DIR/tapkite-devid.keychain-db"
DEVID_PASS="$SIGN_DIR/tapkite-devid.pass"          # 专用钥匙串的随机密码，只存在本机
NOTARY_PROFILE_SET=${NOTARY_PROFILE:+1}         # 显式指定了配置名就必须公证
NOTARY_PROFILE="${NOTARY_PROFILE:-tapkite-notary}"  # notarytool 凭据的配置名（存在 Developer ID 专用钥匙串里）
ENTITLEMENTS="Resources/TapKite.entitlements"
SWIFT_FLAGS=(-swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework Speech -framework AVFoundation -framework SwiftUI -framework IOKit -framework Carbon)

# 临时把钥匙串加进搜索列表再执行命令，结束后恢复原列表：codesign --keychain 只在搜索列表里找身份，
# 证书链（中间证书）也要从搜索列表里补全
with_keychain() {
  local kc="$1"; shift
  local orig=(${(f)"$(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')"})
  local rc=0
  if (( ${orig[(Ie)$kc]} )); then "$@" || rc=$?; return $rc; fi   # 已经在列表里，不用动
  setopt localoptions localtraps
  trap 'security list-keychains -d user -s "${orig[@]}"; exit 130' INT TERM HUP   # 中途按 Ctrl-C 也要恢复
  security list-keychains -d user -s "${orig[@]}" "$kc"
  "$@" || rc=$?
  security list-keychains -d user -s "${orig[@]}"
  return $rc
}
sign_with() { local kc="$1"; shift; with_keychain "$kc" codesign --force --keychain "$kc" "$@" }

# ---------- 导入 Developer ID（专用钥匙串，不改动登录钥匙串）----------
if [ "$1" = "devid-import" ]; then
  P12="$2"; P12_PASS="$3"
  if [ ! -f "$P12" ] || [ ! -f "$P12_PASS" ]; then
    echo "用法：./build.sh devid-import <证书.p12> <密码文件>"; exit 1
  fi
  mkdir -p "$SIGN_DIR"; chmod 700 "$SIGN_DIR"
  if [ ! -f "$DEVID_KC" ]; then
    (umask 077; openssl rand -hex 24 > "$DEVID_PASS")
    security create-keychain -p "$(cat "$DEVID_PASS")" "$DEVID_KC"
    security set-keychain-settings "$DEVID_KC"          # 不自动上锁
  fi
  security unlock-keychain -p "$(cat "$DEVID_PASS")" "$DEVID_KC"
  security import "$P12" -k "$DEVID_KC" -f pkcs12 -P "$(cat "$P12_PASS")" -T /usr/bin/codesign >/dev/null || true   # 已导入过会报已存在
  # 中间证书 Developer ID Certification Authority（G2）：codesign 要把证书链补到 Apple 根证书，系统里不一定有
  G2_CER=/Applications/Xcode.app/Contents/SharedFrameworks/DVTFoundation.framework/Versions/A/Resources/DeveloperIDCA-G2.cer
  if [ ! -f "$G2_CER" ]; then
    G2_CER=$(mktemp); curl -fsSL -o "$G2_CER" https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer || true
  fi
  [ -s "$G2_CER" ] && security import "$G2_CER" -k "$DEVID_KC" >/dev/null 2>&1 || true
  # 允许 codesign 直接取用私钥，签名时不弹钥匙串授权框
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$(cat "$DEVID_PASS")" "$DEVID_KC" >/dev/null
  with_keychain "$DEVID_KC" security find-identity -v -p codesigning "$DEVID_KC"
  echo "✓ 已导入：$DEVID_KC"
  exit 0
fi

# ---------- 公证凭据（App Store Connect API 密钥，存进 Developer ID 专用钥匙串）----------
if [ "$1" = "notary-setup" ]; then
  P8="$2"; KEY_ID="$3"; ISSUER="$4"
  if [ ! -f "$P8" ] || [ -z "$KEY_ID" ]; then
    echo "用法：./build.sh notary-setup <AuthKey_XXXX.p8> <Key ID> [Issuer ID]"; exit 1
  fi
  [ -f "$DEVID_KC" ] || { echo "✗ 先运行 ./build.sh devid-import <证书.p12> <密码文件>"; exit 1; }
  security unlock-keychain -p "$(cat "$DEVID_PASS")" "$DEVID_KC"
  ISSUER_ARGS=(); [ -n "$ISSUER" ] && ISSUER_ARGS=(--issuer "$ISSUER")
  # 存之前会向 Apple 验证一次；个人密钥没有 Issuer ID，notarytool 问到时用空行跳过
  printf '\n' | xcrun notarytool store-credentials "$NOTARY_PROFILE" --key "$P8" --key-id "$KEY_ID" "${ISSUER_ARGS[@]}" --keychain "$DEVID_KC"
  echo "✓ 公证凭据已存入 $DEVID_KC（配置名 $NOTARY_PROFILE），之后 ./build.sh dmg 会自动公证"
  exit 0
fi

# ---------- 更新密钥（Ed25519，存进 Developer ID 专用钥匙串）----------
update_key() { security find-generic-password -a "$UPDATE_KEY_ITEM" -s "$UPDATE_KEY_ITEM" -w "$DEVID_KC" 2>/dev/null }
if [ "$1" = "update-key" ]; then
  [ -f "$DEVID_KC" ] || die "先运行 ./build.sh devid-import <证书.p12> <密码文件>"
  security unlock-keychain -p "$(cat "$DEVID_PASS")" "$DEVID_KC"
  KEY=$(update_key || true)
  case "$2" in
    导出|export)
      [ -n "$KEY" ] && [ -n "$3" ] || die "没有更新密钥，或者没写导出到哪个文件"
      [ ! -e "$3" ] || die "$3 已经存在，换个名字"
      (umask 077; print -r -- "$KEY" > "$3"); echo "✓ 已导出到 $3，存进密码管理器后把它删掉"; exit 0 ;;
    导入|import)
      [ -z "$KEY" ] || die "钥匙串里已经有更新密钥了，不覆盖"
      [ -f "$3" ] || die "找不到 $3"
      KEY=$(<"$3") ;;
    "") [ -n "$KEY" ] || KEY=$(openssl rand -base64 32) ;;
    *) die "用法：./build.sh update-key [导出 <文件> | 导入 <文件>]" ;;
  esac
  # 私钥走标准输入，不出现在进程参数里
  [ -n "$(update_key || true)" ] ||
    print -r -- "add-generic-password -a $UPDATE_KEY_ITEM -s $UPDATE_KEY_ITEM -w $KEY \"$DEVID_KC\"" | security -i >/dev/null
  [ "$(update_key)" = "$KEY" ] || die "更新密钥没存进钥匙串"
  cat > "${TMPDIR:-/tmp}/tapkite-pubkey.swift" <<'SWIFT'
import CryptoKit
import Foundation
let seed = Data(base64Encoded: (readLine() ?? "").trimmingCharacters(in: .whitespaces)) ?? Data()
print(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation.base64EncodedString())
SWIFT
  PUB=$(print -r -- "$KEY" | xcrun swift "${TMPDIR:-/tmp}/tapkite-pubkey.swift") || die "更新密钥的格式不对"
  echo "公钥：$PUB"
  if [ "$PUB" = "$UPDATE_PUBLIC_KEY" ]; then echo "✓ 和 scripts/sparkle.sh 里的一致"
  else echo "✗ 和 scripts/sparkle.sh 里的 UPDATE_PUBLIC_KEY 不一样，把上面这个写进去"; exit 1; fi
  exit 0
fi

MODE="app"; ACTION=""; FAST=""
for a in "$@"; do
  case "$a" in
    lab) MODE="lab" ;;
    run) ACTION="run" ;;
    install) ACTION="install" ;;
    dmg) ACTION="dmg" ;;
    fast) FAST=1 ;;
    *) die "不认识的参数：$a（用法见 build.sh 开头）" ;;
  esac
done

# ---------- 固定签名身份（专用钥匙串，不改动登录钥匙串）----------
has_identity() { security find-identity -p codesigning "$KC" 2>/dev/null | grep -qF "\"$SIGN_NAME\"" }

# 执行一步，平时不出声；失败时说明是哪一步，并打出这条命令自己的输出
step() {
  local what="$1" out; shift
  out=$("$@" 2>&1) && return 0
  echo "✗ ${what}失败：" >&2
  echo "$out" | sed 's/^/    /' >&2
  return 1
}

create_identity() {
  local tmp="$1" openssl="${OPENSSL:-/usr/bin/openssl}"   # 系统自带的就够用；想换一个时设置 OPENSSL
  local legacy=()
  # OpenSSL 3 起默认的加密方式 security import 读不了，要加 -legacy；系统自带的 LibreSSL 不认识这个参数，也不需要
  "$openssl" pkcs12 -help 2>&1 | grep -q -- '-legacy' && legacy=(-legacy)
  # 选项写进配置文件，不用 -addext，也不读 openssl 自己的配置
  cat > "$tmp/req.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGN_NAME
[ext]
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
basicConstraints = critical,CA:false
CNF
  step "生成签名证书（$openssl）" "$openssl" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -config "$tmp/req.cnf" \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" || return 1
  step "打包签名证书（$openssl）" "$openssl" pkcs12 -export "${legacy[@]}" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -out "$tmp/id.p12" -passout pass:tapkite -name "$SIGN_NAME" || return 1
  step "新建签名用的钥匙串" security create-keychain -p "$KC_PASS" "$KC" || return 1
  step "设置签名用的钥匙串" security set-keychain-settings "$KC" || return 1
  step "解锁签名用的钥匙串" security unlock-keychain -p "$KC_PASS" "$KC" || return 1
  step "导入签名证书" security import "$tmp/id.p12" -k "$KC" -P tapkite -T /usr/bin/codesign || return 1
  has_identity || { echo "✗ 证书导入了，但钥匙串里找不到签名身份「$SIGN_NAME」" >&2; return 1 }
}

ensure_identity() {
  mkdir -p "$SIGN_DIR"
  if [ -f "$KC" ]; then
    # 打不开时不自动删：换了身份，系统权限要全部重新授权，让用户自己决定
    step "解锁签名用的钥匙串" security unlock-keychain -p "$KC_PASS" "$KC" ||
      die "钥匙串打不开：$KC
  删掉这个文件再运行，会重新生成签名身份（辅助功能等权限要重新授权一次）。"
    # 上次做到一半就停了：里面没有能用的身份，删掉重来
    has_identity || { echo "▸ 上次的签名身份没建完，重新来"; security delete-keychain "$KC" 2>/dev/null || rm -f "$KC" }
  fi
  if [ ! -f "$KC" ]; then
    echo "▸ 生成本地代码签名身份（仅首次）"
    local tmp=$(mktemp -d) rc=0
    create_identity "$tmp" || rc=1
    rm -rf "$tmp"
    if [ $rc != 0 ]; then
      security delete-keychain "$KC" 2>/dev/null || rm -f "$KC"
      die "没有建成本地签名身份，应用没有签名。解决上面的问题后重新运行即可。"
    fi
  fi
  # 允许 codesign 直接用私钥，不弹授权框。每次都设一遍，上次停在这一步之前也能补上
  step "授权 codesign 使用签名身份" security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC"
}

# ---------- 编译 ----------
prepare_toolchain
mkdir -p "$BUILD" "$APP_STAGE"
if [ "$MODE" = "lab" ]; then
  SOURCES=(Sources/Core.swift Tests/TouchLab/main.swift)
else
  SOURCES=(Sources/*.swift)
fi
if [ -n "$FAST" ]; then
  [ "$ACTION" = "dmg" ] && die "打 DMG 要用优化过的构建，去掉 fast"
  SWIFT_FLAGS+=(-Onone -wmo -num-threads 6)
  echo "▸ 编译 ($MODE，不优化)…"
else
  SWIFT_FLAGS+=(-O)
  echo "▸ 编译 ($MODE)…要好几分钟，中途没有输出是正常的（只想试改动用 ./build.sh fast）"
fi
# 自动更新：打 DMG、并且本机存着更新密钥时带上
UPDATES="$TAPKITE_UPDATES"
if [ "$ACTION" = "dmg" ] && [ -f "$DEVID_KC" ] && [ -f "$DEVID_PASS" ]; then
  security unlock-keychain -p "$(cat "$DEVID_PASS")" "$DEVID_KC"
  [ -z "$(update_key || true)" ] || UPDATES=1
fi
[ "$MODE" = "app" ] || UPDATES=""
if [ -n "$UPDATES" ]; then
  prepare_sparkle
  SWIFT_FLAGS+=(-D SPARKLE -F "$SPARKLE_DIR" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
# 经过 xcrun：PATH 里排在前面的可能是另外装的 Swift 工具链，和当前 SDK 对不上
xcrun swiftc "${SWIFT_FLAGS[@]}" "${SOURCES[@]}" -o "$APP_STAGE/$APP_NAME.bin"

# ---------- 打包 ----------
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Info.plist "$APP/Contents/Info.plist"
mv "$APP_STAGE/$APP_NAME.bin" "$APP/Contents/MacOS/$APP_NAME"
cp Resources/{AppIcon.icns,TapKiteMenuTemplate.png,TapKiteMenuTemplate@2x.png} "$APP/Contents/Resources/"
# Pi 的 ACP 转换脚本（Pi 没有 ACP，只有自己的 RPC；见脚本开头的说明）
cp Resources/pi-acp-bridge.mjs "$APP/Contents/Resources/"
if [ -n "$UPDATES" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  FW="$APP/Contents/Frameworks/Sparkle.framework"
  ditto --noextattr "$SPARKLE_DIR/Sparkle.framework" "$FW"
  # XPC 服务只给沙盒里的应用用；头文件只在编译时用
  rm -rf "$FW"/{XPCServices,Headers,PrivateHeaders,Modules} "$FW"/Versions/B/{XPCServices,Headers,PrivateHeaders,Modules}
  cp "$SPARKLE_DIR/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
  plist_add() { /usr/libexec/PlistBuddy -c "Add :$1 $2 $3" "$APP/Contents/Info.plist" }
  plist_add SUFeedURL string "$UPDATE_FEED"
  plist_add SUPublicEDKey string "$UPDATE_PUBLIC_KEY"
  plist_add SUEnableAutomaticChecks bool true
  plist_add SUAutomaticallyUpdate bool true
  plist_add SUScheduledCheckInterval integer 86400
  # 更新信息和安装包都要先对上签名，再去读、去解开
  plist_add SUVerifyUpdateBeforeExtraction bool true
  plist_add SURequireSignedFeed bool true
fi

# ---------- 签名 ----------
DEVID=""
if [ -f "$DEVID_KC" ] && [ -f "$DEVID_PASS" ]; then
  security unlock-keychain -p "$(cat "$DEVID_PASS")" "$DEVID_KC"
  # 登记过团队（git config tapkite.releaseTeam <Team ID>）就只认它的证书：钥匙串里可能不止一张。没登记就取第一张
  TEAM=$(git config tapkite.releaseTeam 2>/dev/null || true)
  DEVID=$(with_keychain "$DEVID_KC" security find-identity -v -p codesigning "$DEVID_KC" | grep "Developer ID Application" | grep -F "${TEAM:+($TEAM)}" | awk 'NR == 1 {print $2}')
  [ -n "$DEVID" ] || [ -z "$TEAM" ] || die "钥匙串里没有团队 $TEAM 的 Developer ID 证书，先运行 ./build.sh devid-import"
fi
if [ -n "$DEVID" ]; then
  # 强化运行时；DMG 版带安全时间戳（公证要求），开发版不联网取时间戳
  [ "$ACTION" = "dmg" ] && TS="--timestamp" || TS="--timestamp=none"
  # 从里往外签：框架里的两个小程序、框架，最后是应用
  if [ -n "$UPDATES" ]; then
    for part in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
      sign_with "$DEVID_KC" --sign "$DEVID" --options runtime "$TS" "$part"
    done
  fi
  sign_with "$DEVID_KC" --sign "$DEVID" --options runtime --entitlements "$ENTITLEMENTS" "$TS" "$APP"
else
  if [ "$ACTION" = "dmg" ]; then
    echo "✗ 打 DMG 需要 Developer ID 身份：先运行 ./build.sh devid-import <证书.p12> <密码文件>"; exit 1
  fi
  ensure_identity
  if [ -n "$UPDATES" ]; then
    for part in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do sign_with "$KC" --sign "$SIGN_NAME" "$part"; done
  fi
  sign_with "$KC" --sign "$SIGN_NAME" "$APP"
fi
codesign --verify --strict "$APP"
echo "▸ 签名：$(codesign -d -r- "$APP" 2>&1 | grep designated)"
rm -rf "$BUILD/$APP_NAME.app"
ditto --noextattr "$APP" "$BUILD/$APP_NAME.app"   # 在老位置留一份（之后被同步加上的扩展属性不影响已有的签名）

# ---------- DMG ----------
# 提交公证并等出结果；没通过就把 Apple 返回的日志打出来后退出
notarize() {
  local f="$1" out id
  out=$(xcrun notarytool submit "$f" --keychain-profile "$NOTARY_PROFILE" --keychain "$DEVID_KC" --wait 2>&1) || true
  if ! echo "$out" | grep -q "status: Accepted"; then
    echo "$out" | sed 's/^/    /'
    id=$(echo "$out" | awk '$1 == "id:" {print $2; exit}')
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" --keychain "$DEVID_KC" 2>&1 | sed 's/^/    /'
    echo "✗ 公证没通过：$f"; exit 1
  fi
  echo "    通过（$(echo "$out" | awk '$1 == "id:" {print $2; exit}')）"
}
if [ "$ACTION" = "dmg" ]; then
  codesign --verify --deep --strict "$APP"
  NOTARIZE=0
  if [ -n "$NOTARY_PROFILE_SET" ] || security find-generic-password -a "com.apple.gke.notary.tool.saved-creds.$NOTARY_PROFILE" "$DEVID_KC" >/dev/null 2>&1; then
    NOTARIZE=1
    # 先给 App 本身公证并钉上票据：用户把它从 DMG 拷出来后，离线也能通过门禁
    echo "▸ 公证 App（$NOTARY_PROFILE，几分钟）…"
    ditto -c -k --keepParent "$APP" "$BUILD/notarize.zip"
    notarize "$BUILD/notarize.zip"
    rm -f "$BUILD/notarize.zip"
    xcrun stapler staple -q "$APP"
  else
    echo "▸ 没存公证凭据（./build.sh notary-setup），跳过公证：别人第一次打开要在「隐私与安全性」里点「仍要打开」"
  fi
  VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
  VOLNAME="TapKite"
  DMG="$BUILD/$APP_NAME-$VERSION.dmg"
  STAGE="$APP_STAGE/dmg-stage"; RW="$APP_STAGE/dmg-rw.dmg"
  rm -rf "$STAGE" "$RW" "$DMG"
  mkdir -p "$STAGE/.background"
  ditto "$APP" "$STAGE/$APP_NAME.app"
  ln -s /Applications "$STAGE/Applications"
  cp Resources/dmg-background.tiff "$STAGE/.background/background.tiff"
  cp Resources/AppIcon.icns "$STAGE/.VolumeIcon.icns"
  echo "▸ 制作磁盘映像…"
  hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -format UDRW -ov "$RW"
  MNT=$(hdiutil attach -nobrowse -noautoopen -noverify "$RW" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')
  [ -d "$MNT" ] || { echo "✗ 挂载失败"; exit 1; }
  # 窗口布局：640×400，图标 128；位置与 scripts/make-icon.swift 画的背景箭头对齐
  xcrun swiftc -O scripts/dmg-layout.swift -o "$BUILD/dmg-layout"
  "$BUILD/dmg-layout" "$MNT" --window 640x400 --icon-size 128 --text-size 13 \
    --background .background/background.tiff --item "$APP_NAME.app=170,190" --item "Applications=470,190"
  xcrun SetFile -a C "$MNT"                                  # 卷宗用 .VolumeIcon.icns 作图标
  sync
  hdiutil detach -quiet "$MNT"
  hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG"
  rm -rf "$STAGE" "$RW"
  sign_with "$DEVID_KC" --sign "$DEVID" --timestamp "$DMG"
  if [ "$NOTARIZE" = 1 ]; then
    echo "▸ 公证 DMG…"
    notarize "$DMG"
    xcrun stapler staple -q "$DMG"
  fi
  echo "▸ 门禁评估："
  spctl -a -vv -t exec "$APP" 2>&1 | sed 's/^/    /' || true
  spctl -a -vv -t open --context context:primary-signature "$DMG" 2>&1 | sed 's/^/    /' || true
  echo "✓ 完成：$DMG"
  exit 0
fi

TARGET="$APP"
if [ "$ACTION" = "install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME.app"
  ditto --noextattr "$APP" "$HOME/Applications/$APP_NAME.app"
  TARGET="$HOME/Applications/$APP_NAME.app"
  echo "▸ 已安装到 $TARGET"
fi

if [ -n "$ACTION" ]; then
  pkill -x "$APP_NAME" 2>/dev/null && sleep 0.5 || true
  open -g "$TARGET"   # 后台启动：不抢前台（否则系统会把前台交给别的应用，可能切走当前的桌面空间）
  echo "▸ 已启动"
fi
echo "✓ 完成：$TARGET"
