# Decisions

The Architect owns this file. Add one entry for each decision. Do not delete entries. If a decision changes, add a new entry that points to the old one.

Entry format:

```markdown
## DEC-<n>: <title>
Date: YYYY-MM-DD
Options: <option A>; <option B>
Decision: <the selected option>
Reason: <one or two sentences>
```

## DEC-1: Companion concept
Date: 2026-11-21
Options: A Moss; B Wick; C Sprout (design/companion-concepts.md)
Decision: C Sprout.
Reason: Sprout has no face, so it does not look like it watches the user of an app that measures input. Leaf rotation costs less CPU than flame particles and glow, and the open, drooped and folded leaves show the states with no medical meaning.

## DEC-2: Feature row storage format
Date: 2026-11-21
Options: one row for each sensor for each window, with a name-to-value dictionary; one SwiftData model with one column for each feature
Decision: One `FeatureRow` for each sensor for each window. Values are a JSON `[String: Double]`. Each row has `schemaVersion`, UTC `windowStart`, `utcOffsetMinutes`, local `day` and `coverageSeconds` (SPEC.md Section 2.4).
Reason: New sensors and new schema versions need no SwiftData migration. Rows are deleted after 30 days, so the format must be correct before Phase 2 collects data.

## DEC-3: Tells day and night attribution
Date: 2026-11-21
Options: local calendar day, with the night before attributed to the day; a day that starts at 04:00
Decision: Day D is the local calendar date. Day features close at 04:00 on D+1. Night features (`activity.late_input_min`, `activity.sleep_*`) use 18:00 on D-1 to 14:00 on D.
Reason: The check-in of day D comes after the night before. Calendar dates are simple to compare with check-ins and to export.

## DEC-4: Phase 2 feature set, schema version 1
Date: 2026-11-21
Options: the names and formulas in SPEC.md Sections 3.2 and 3.3; a smaller set with only key count and median IKI
Decision: SPEC.md Sections 3.2 and 3.3 are schema version 1 of `keyboard`, `activity` and `appswitch`.
Reason: Old rows cannot be calculated again after 30 days (PLAN.md Section 6). A wide first set gives G1 more candidates. G1 still selects no more than 8 model features.

## DEC-5: Check-in label schema
Date: 2026-11-21
Options: one check-in for each day with energy, mood and social, each an optional integer 1 to 5; more than one check-in each day
Decision: One `CheckIn` for each day. A new save on the same day replaces it. An item can be skipped. Kept 30 days.
Reason: The model predicts one daily score (PLAN.md Section 6). Optional items keep a partial check-in useful.

## DEC-6: Daily summary content
Date: 2026-11-21
Options: summaries with 6 day features and no labels; summaries with labels
Decision: `DailySummary` keeps only the 6 names in SPEC.md Section 3.5. It has no check-in scores. It is kept until "Delete all data".
Reason: PLAN.md Section 4.3 keeps labels 30 days and summaries longer. Labels in summaries would keep labels longer than 30 days. Haptic week needs only 30 days of check-ins.

## DEC-7: App identity on disk
Date: 2026-11-21
Options: category only; bundle ID
Decision: Only the `AppCategory` (5 values, SPEC.md Section 3.4) goes into a sample. Bundle IDs and app names stay in memory. Activations of Tells are dropped.
Reason: A bundle ID can show private use. PLAN.md Section 6 needs only the category for normalization.

## DEC-8: Missing values
Date: 2026-11-21
Options: an absent key; NaN; 0
Decision: An absent key is a missing value. 0 is a measured zero. No row means the sensor did not run.
Reason: The model and the "not enough data" states must not read a missing value as zero (check 4).

## DEC-9: App Sandbox and network entitlements, Phases 1 to 4
Date: 2026-11-21
Options: App Sandbox on with no network entitlement; App Sandbox off
Decision: App Sandbox on. No network client or server entitlement. The store is in the app container. This confirms D-017 for Phases 1 to 4. GD-1 in `GATES.md` decides private sensors before P5.2.
Reason: The system then blocks network calls (hard rule 4). The listen-only event tap, idle time and `NSWorkspace` work in the sandbox. Confirm the event tap in P2.1.

## DEC-10: Hardware out of scope
Date: 2026-11-21
Options: add the lid angle sensor and headphone motion; leave them out
Decision: Leave them out. Answers to "Open points for the Architect" in design/hardware.md: the lid angle IDs and the shared hub question are not necessary; the sandbox point goes to GD-1.
Reason: PLAN.md does not list them. Adding a sensor changes the feature set, and that needs the gates (hard rule 7).

## DEC-11: Protocol location
Date: 2026-11-21
Options: `Sensor`, `SensorSample`, `FeatureExtractor`, `FeatureStore`, `ModelProvider` in `TellsCore` and `InsightExperience` in `CompanionUI`; `Sensor` in `MacSensors`
Decision: The first option (SPEC.md Section 2).
Reason: A future `IOSSensors` target can conform to `Sensor` with only `TellsCore`. `InsightExperience` returns a SwiftUI view, so it cannot be in pure `TellsCore`.

## DEC-12: Key event data
Date: 2026-11-21
Options: read no key code, pair key up to key down first-in first-out; read the key code in memory to pair holds
Decision: The tap callback reads only the event type, the time and the autorepeat flag. `SensorSample` has no key code field. Holds pair first-in, first-out.
Reason: Hard rule 2. A small hold error during key roll-over is acceptable.

## DEC-13: Retention rule
Date: 2026-11-21
Options: delete rows with a day before today minus 30 days, at start and at day close; delete by row age in hours
Decision: The first option (SPEC.md Section 4.3).
Reason: Whole days are simple to test and match the day features.

## DEC-14: Screen lock stop source
Date: 2026-11-21
Options: undocumented distributed notifications `com.apple.screenIsLocked` and `com.apple.screenIsUnlocked` in `SensorHub`; public `NSWorkspace` display sleep and session notifications; an optional plugin with the undocumented notifications, behind a flag
Decision: Public `NSWorkspace` display sleep and session notifications (SPEC.md 1.4, D-047). No plugin for the undocumented notifications.
Reason: Hard rule 5 does not let `SensorHub` use undocumented APIs. The public notifications are in the macOS SDK headers (`AppKit/NSWorkspace.h`) and cover display sleep, fast user switching and the login window.

## DEC-15: Package layout
Date: 2026-11-21
Options: two SwiftPM packages (`TellsCore/`; `TellsMac/` with `MacSensors` and `CompanionUI`) and an `App/` target from `project.yml`; one package with all targets
Decision: The first option, as in the CLAUDE.md "Package map" (D-001, D-002). Swift tools 6.2, Swift 6 language mode. `TellsMac` uses `TellsCore` by local path. `App/Resources/Info.plist` is made by XcodeGen and git ignores it. Sandbox entitlement in `App/Resources/Tells.entitlements` (D-017). Signing: D-048.
Reason: `TellsCore` builds alone for iOS 26, and `swift build` works for each package without Xcode.

## DEC-16: Check-in write in InsightContext, and today's model input
Date: 2026-11-21
Options: (a) `InsightContext` has `store: any FeatureStore`; `InsightContext` has `store: any FeatureReader` and one `saveCheckIn` closure. (b) `predict` reads a `FeatureVector` with a reserved window count feature; `TodayFeatures.build` makes today's vector and `predict` gets `windowCount` as a separate parameter.
Decision: (a) `FeatureStore` now inherits the read-only `FeatureReader`. `InsightContext` has `store: any FeatureReader` and `saveCheckIn: @Sendable (CheckIn) async throws -> Void`. (b) `TodayFeatures.build(day:rows:extractors:)` is a pure function in `TellsCore`. It runs the `extractDay` of each extractor on today's rows so far. `predict(_:day:windowCount:)` gets the window count as a parameter (SPEC.md Sections 2.4, 2.5, 2.7).
Reason: (a) "You vs. your Mac" and "What-if sliders" must save today's check-in, but no experience can save rows or delete data. (b) A `DailyRow` exists only after 04:00 on day+1. A reserved feature would put a value that is not a feature into the model input.

## DEC-17: Sprout scattered state without side arcs
Date: 2026-12-05
Options: keep the 4 side arcs around the pot in `Scattered`; remove the side arcs and show only the leaf pose and fast sway
Decision: Remove the 4 side arcs around the pot in `SproutScene` (`design/companion-concepts.md`, `design/mockups/sprout-scattered.svg`).
Reason: The leaf angles and fast 0.6 s sway show the scattered state cleanly without extra marks next to the pot.

## DEC-18: App Sandbox stays on in Phase 5 (GD-1)
Date: 2026-12-14
Options: (a) keep App Sandbox on and drop any private sensor that needs it off; (b) a separate helper without App Sandbox for private sensors only; (c) turn App Sandbox off for the app
Decision: Option (a). Keep App Sandbox on and drop any private sensor that fails inside it (closes GD-1 in `GATES.md`, continues DEC-9).
Reason: Keeping App Sandbox on keeps the store in the app container and lets the system block network calls (hard rule 4). Test each private sensor in Phase 5 inside the sandbox and drop any sensor that fails.

## DEC-19: Tells day boundary at 00:00 midnight
Date: 2026-12-15
Options: keep the 04:00 day close and day start (DEC-3); move the Tells day boundary to 00:00 midnight local time
Decision: Day D starts at 00:00 and closes at 00:00 on D+1, local time. This supersedes the 04:00 day boundary in DEC-3 and DEC-16. Day features cover 00:00 on D to 00:00 on D+1. Night features (`activity.sleep_*`) still use 18:00 on D-1 to 14:00 on D, and `activity.late_input_min` uses 22:00 on D-1 to 04:00 on D.
Reason: A 00:00 boundary matches the local calendar day, `WindowClock` row days, and `design/experiences.md` midnight rules without a 4-hour offset. Keeping `activity.late_input_min` from 22:00 on D-1 to 04:00 on D still catches late Mac use after midnight.

## DEC-20: Cute pot face and expressions on Sprout
Date: 2026-12-14
Options: keep Sprout without a face (DEC-1); add a minimal smiley face and 5 state expressions on the pot
Decision: Add a minimal smiley face on the front of the pot in `SproutScene` (`Normal` dot eyes + smile, `Drifting` half-lidded eyes + wavy mouth, `Scattered` wide eyes + "o" mouth, `Social` happy curved eyes + rosy cheeks + wide smile, `Asleep` closed eyes + calm mouth), updating `design/companion-concepts.md` and `design/mockups/sprout-*.svg`.
Reason: The operator asked for a friendly smiley face and expressions on the plant pot. Using `SKShapeNode` paths preserves the zero-text rule and blends cleanly across state changes.
