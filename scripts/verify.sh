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
# DEFAULT: D-116. Give the preview its own sandbox and temporary build folder.
build_dir=$(mktemp -d "$PWD/.build/preview.XXXXXX")
preview_pid=
cleanup_preview() {
  if [[ -n "$preview_pid" ]]; then
    kill "$preview_pid" 2>/dev/null || true
    wait "$preview_pid" 2>/dev/null || true
  fi
  rm -rf -- "$build_dir"
}
trap cleanup_preview EXIT

xcodebuild build -project Tells.xcodeproj -scheme Tells -destination 'platform=macOS' \
  -configuration Debug -derivedDataPath "$build_dir" PRODUCT_BUNDLE_IDENTIFIER=dev.tells.Verification \
  >"$build_log" 2>&1

# Launch the executable directly so we can check and stop only this child.
"$build_dir/Build/Products/Debug/Tells.app/Contents/MacOS/Tells" &
preview_pid=$!
sleep 1
if ! kill -0 "$preview_pid" 2>/dev/null; then
  echo "FAIL  Tells.app preview exited during startup" >&2
  exit 1
fi
echo "PASS  Tells.app preview started (PID $preview_pid)"
