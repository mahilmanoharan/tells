#!/usr/bin/env bash
# End-to-end verification driver for Tells:
# 1) Deterministic static analysis (lint.sh)
# 2) Full unit, fuzz, integration & iOS build suite (test.sh)
# 3) Thread Sanitizer suite (test.sh --tsan)
# 4) Build Tells.app, launch preview, and verify live process
set -euo pipefail
cd "$(dirname "$0")/.."

echo "=== 1/4 Static architecture, privacy & copy lint ==="
bash scripts/lint.sh

echo "=== 2/4 Full test suite (TellsCore, TellsMac, Tells app, iOS build) ==="
bash scripts/test.sh

echo "=== 3/4 Thread Sanitizer suite ==="
bash scripts/test.sh --tsan

echo "=== 4/4 Build and launch Tells.app preview ==="
build_log=.build/test-logs/Tells_preview_build.log
mkdir -p .build/test-logs
xcodebuild build -project Tells.xcodeproj -scheme Tells -destination 'platform=macOS' >"$build_log" 2>&1
app_dir=$(xcodebuild -project Tells.xcodeproj -scheme Tells -destination 'platform=macOS' -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/BUILT_PRODUCTS_DIR =/{print $2; exit}')
app_path="$app_dir/Tells.app"
if [ ! -d "$app_path" ]; then
  echo "FAIL  Preview binary not found at $app_path" >&2
  exit 1
fi

pkill -x Tells >/dev/null 2>&1 || true
sleep 0.5
open "$app_path"
sleep 1
if pgrep -x Tells >/dev/null 2>&1; then
  pid=$(pgrep -x Tells | head -n 1)
  echo "PASS  Tells.app preview running (PID $pid, path: $app_path)"
else
  echo "FAIL  Tells.app failed to stay running after launch" >&2
  exit 1
fi
