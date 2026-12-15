#!/usr/bin/env bash
# Deterministic architecture, privacy, and copy lint rules (enforces CLAUDE.md & SPEC.md in code).
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import pathlib
import re
import sys

ROOT = pathlib.Path(".")
errors = []

def fail(rule: str, location: str, why: str, fix: str):
    errors.append(f"[{rule}] {location}\n  Why: {why}\n  Fix: {fix}")

def swift_files(*dirs: str):
    for d in dirs:
        base = ROOT / d
        if base.exists():
            yield from sorted(base.rglob("*.swift"))

# 1. TellsCore must stay pure Swift (iOS 26 compatible, SPEC.md 1.1, DEC-11).
forbidden_core_imports = {
    "AppKit", "SwiftUI", "Cocoa", "IOKit", "CoreGraphics", "UIKit", "AVFoundation", "SpriteKit", "Network"
}
for path in swift_files("TellsCore/Sources"):
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        m = re.match(r"^\s*import\s+([A-Za-z0-9_]+)", line)
        if m and m.group(1) in forbidden_core_imports:
            fail(
                "CORE-PURE-SWIFT",
                f"{path}:{lineno}",
                f"TellsCore imported `{m.group(1)}`, breaking iOS 26 / pure Swift isolation (SPEC.md 1.1).",
                "Keep TellsCore limited to Foundation, SwiftData, and Synchronization; move macOS/UI code to MacSensors or CompanionUI.",
            )

# 2. Hard Rule 4: No network APIs in Swift sources, and App Sandbox enabled with no network entitlements.
network_patterns = [
    (r"\bURLSession\b", "URLSession"),
    (r"\bNSURLConnection\b", "NSURLConnection"),
    (r"\bNWConnection\b", "NWConnection"),
    (r"^\s*import\s+Network\b", "import Network"),
    (r"^\s*import\s+CFNetwork\b", "import CFNetwork"),
]
for path in swift_files("TellsCore/Sources", "TellsMac/Sources", "App/Sources"):
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        for pat, label in network_patterns:
            if re.search(pat, line):
                fail(
                    "NO-NETWORK",
                    f"{path}:{lineno}",
                    f"Found `{label}` (Hard Rule 4 forbids sending data off the Mac).",
                    "Remove all networking code and keep processing strictly local.",
                )

for ent in [ROOT / "App/Resources/Tells.entitlements", ROOT / "App/Resources/Tells.debug.entitlements"]:
    text = ent.read_text()
    if "com.apple.security.app-sandbox" not in text or "<true/>" not in text:
        fail(
            "SANDBOX-REQUIRED",
            str(ent),
            "App Sandbox must stay enabled in Phases 1-4 (DEC-9).",
            "Restore `com.apple.security.app-sandbox` = true.",
        )
    for bad in ["com.apple.security.network.client", "com.apple.security.network.server"]:
        if bad in text:
            fail(
                "NO-NETWORK-ENTITLEMENT",
                str(ent),
                f"Entitlement `{bad}` violates Hard Rule 4 & DEC-9.",
                "Remove all network entitlements.",
            )

# 3. Hard Rules 2, 3, 5 & DEC-12/14: No keyCodes, window titles, private screen-lock notifications, or dlopen/dlsym in always-on code.
privacy_patterns = [
    (r"\bkeyboardEventKeycode\b", "keyboardEventKeycode"),
    (r"\bCGEventKeyboardGetUnicodeString\b", "CGEventKeyboardGetUnicodeString"),
    (r"\bkCGWindowName\b", "kCGWindowName"),
    (r"com\.apple\.screenIsLocked", "com.apple.screenIsLocked"),
    (r"com\.apple\.screenIsUnlocked", "com.apple.screenIsUnlocked"),
    (r"\bdlopen\s*\(", "dlopen"),
    (r"\bdlsym\s*\(", "dlsym"),
    (r"\bNSSelectorFromString\b", "NSSelectorFromString"),
    (r"\bflagsChanged\b", "flagsChanged event mask"),
]
for path in swift_files("TellsCore/Sources", "TellsMac/Sources", "App/Sources"):
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        code_part = line.split("//", 1)[0]
        for pat, label in privacy_patterns:
            if re.search(pat, code_part):
                fail(
                    "PRIVACY-PUBLIC-API",
                    f"{path}:{lineno}",
                    f"Found `{label}` outside allowed private-sensor plugin boundary (Hard Rules 2, 3, 5 / DEC-12 / DEC-14).",
                    "Record only timing (`keyDown`/`keyUp` + autorepeat) and public `NSWorkspace` / `IOKit` APIs.",
                )

# 4. Ban imperative Timer (use Task.sleep or SpriteKit SKAction to avoid idle work / leaks).
for path in swift_files("TellsCore/Sources", "TellsMac/Sources", "App/Sources"):
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        code_part = line.split("//", 1)[0]
        if re.search(r"\bTimer\.(scheduledTimer|publish)\b", code_part):
            fail(
                "NO-IMPERATIVE-TIMER",
                f"{path}:{lineno}",
                "Imperative `Timer` APIs are banned; they easily leak across close/stop.",
                "Use cancellable structured concurrency (`Task.sleep`) cancelled in `stop()`, or SpriteKit `SKAction`.",
            )

# 5. Hard Rule 6 & experiences.md 1.1: Scan all Swift string literals in UI/App for banned medical/causal words.
banned_words = [
    "diagnose", "disorder", "symptom", "illness", "disease", "treatment", "therapy",
    "health", "burnout", "depression", "anxiety", "fatigue", "sleep quality",
    "you are tired", "bad day", "best week", "improves", "treats", "causes", "cause ",
]
string_re = re.compile(r'"((?:[^"\\]|\\.)*)"')
for path in swift_files("TellsMac/Sources/CompanionUI", "App/Sources"):
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        code_part = line.split("//", 1)[0]
        for m in string_re.finditer(code_part):
            literal = m.group(1).lower()
            for word in banned_words:
                if word in literal:
                    fail(
                        "NO-MEDICAL-CLAIMS",
                        f"{path}:{lineno}",
                        f'String literal "{m.group(1)}" contains banned medical/causal phrase `{word}` (Hard Rule 6, experiences.md 1.1).',
                        'Rewrite in plain neutral observation language using "predicts" rather than "causes".',
                    )

# 6. CLAUDE.md Rule 11: No emojis in Sources, Tests, scripts, or README.md.
emoji_re = re.compile(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]")
text_targets = list(swift_files("TellsCore", "TellsMac", "App")) + [ROOT / "README.md"]
for path in text_targets:
    if not path.exists():
        continue
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        if emoji_re.search(line):
            fail(
                "NO-EMOJIS",
                f"{path}:{lineno}",
                "CLAUDE.md Rule 11 forbids emojis in docs and code.",
                "Replace emojis with plain text or SF Symbols.",
            )

# 7. Every `// DEFAULT: D-xxx` comment must be registered in DEFAULTS.md.
defaults_md = (ROOT / "DEFAULTS.md").read_text()
registered_defaults = set(re.findall(r"\|\s*(D-\d+)\s*\|", defaults_md))
default_ref_re = re.compile(r"//\s*DEFAULT:\s*(D-\d+)")
for path in list(swift_files("TellsCore", "TellsMac", "App")) + [ROOT / "scripts/test.sh"]:
    for lineno, line in enumerate(path.read_text().splitlines(), 1):
        for did in default_ref_re.findall(line):
            if did not in registered_defaults:
                fail(
                    "DEFAULT-REGISTERED",
                    f"{path}:{lineno}",
                    f"`{did}` is referenced in code but missing from DEFAULTS.md.",
                    f"Add a row for `{did}` in DEFAULTS.md with an empty Answer column.",
                )

# 8. Any CompanionUI file defining `clearStoredState(defaults:` (other than NudgeCoordinator) must conform to StoredStateResetting
#    and be listed in ExperienceStorage.resettableExperiences.
exp_file = (ROOT / "TellsMac/Sources/CompanionUI/InsightExperience.swift").read_text()
for path in swift_files("TellsMac/Sources/CompanionUI"):
    text = path.read_text()
    if "func clearStoredState(defaults:" in text and path.name not in ("Nudge.swift", "InsightExperience.swift"):
        m = re.search(r"final class (\w+)\s*:\s*([^\{]+)\{", text)
        if not m or "StoredStateResetting" not in m.group(2):
            fail(
                "STORED-STATE-REGISTRY",
                str(path),
                "Defines `clearStoredState(defaults:)` without conforming to `StoredStateResetting`.",
                "Conform the InsightExperience class to `StoredStateResetting` and add it to `ExperienceStorage.resettableExperiences`.",
            )
        elif f"{m.group(1)}.self" not in exp_file:
            fail(
                "STORED-STATE-REGISTRY",
                str(path),
                f"`{m.group(1)}` conforms to `StoredStateResetting` but is missing from `ExperienceStorage.resettableExperiences`.",
                f"Add `{m.group(1)}.self` to `ExperienceStorage.resettableExperiences` in InsightExperience.swift.",
            )

if errors:
    print(f"LINT FAILED ({len(errors)} issue(s)):\n", file=sys.stderr)
    print("\n\n".join(errors), file=sys.stderr)
    sys.exit(1)

print("PASS  lint (architecture, privacy, copy, timers, defaults, reset registry)")
PY
