#!/bin/bash
# 哪些源码没有自动测试覆盖。先跑 TAPKITE_TEST_COVERAGE=1 scripts/test.sh，再跑这个，按没覆盖的行数从多到少列。
# 只算链接了源码库的测试；OfflineCoordinator 这类自己编源码片段的不算在内。
set -euo pipefail
cd "$(dirname "$0")/../build/tests/coverage" 2>/dev/null || { echo "✗ 先跑 TAPKITE_TEST_COVERAGE=1 scripts/test.sh" >&2; exit 1; }
xcrun llvm-profdata merge -sparse ./*.profraw -o all.profdata
objects=(); for f in *.profraw; do objects+=(-object "${f%.profraw}"); done
xcrun llvm-cov report "${objects[@]}" -instr-profile all.profdata -ignore-filename-regex 'Tests/|build/' 2>/dev/null |
  awk '$1 ~ /\.swift$/ { n = split($1, p, "/"); printf "%6d 行没覆盖  %7s  %s\n", $9, $10, p[n] } $1 == "TOTAL" { print "        合计覆盖 " $10 > "/dev/stderr" }' | sort -rn
