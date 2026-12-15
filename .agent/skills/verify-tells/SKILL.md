---
name: verify-tells
description: Run deterministic verification for Tells (lint, unit/fuzz tests, Thread Sanitizer, and live Tells.app preview check) using the feature map.
---

# Verify Tells

Use this skill before considering any change to Tells complete.

1. Consult `design/feature-map.md` to map the changed feature to its user entry point, accessibility handle, and test suite.
2. Run `bash scripts/lint.sh` first to catch pure-Swift isolation errors, privacy/network violations, banned medical copy, imperative timers, unregistered `D-xxx` defaults, or missing `StoredStateResetting` registrations.
3. Run `bash scripts/verify.sh` to execute:
   - `scripts/lint.sh`
   - `scripts/test.sh` (including property-based fuzz tests and `TellsCore` iOS build)
   - `scripts/test.sh --tsan`
   - `Tells.app` build + launch + live process verification
4. Never bypass lint rules or silence test assertions. Fix the underlying API or state-machine root cause.
