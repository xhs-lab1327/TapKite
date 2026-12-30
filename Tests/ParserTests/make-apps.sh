#!/bin/bash
# 照 apps.txt 造一批只有名字的空应用：make-apps.sh <目录>
set -euo pipefail
list="$(dirname "$0")/apps.txt"
grep -v '^#' "$list" | while IFS='|' read -r id en zh; do
  c="$1/$en.app/Contents"
  mkdir -p "$c/MacOS" "$c/Resources/zh-Hans.lproj"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string><key>CFBundleName</key><string>%s</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>\n' "$id" "$en" > "$c/Info.plist"
  [ -z "$zh" ] || printf '"CFBundleDisplayName" = "%s";\n' "$zh" > "$c/Resources/zh-Hans.lproj/InfoPlist.strings"
done
