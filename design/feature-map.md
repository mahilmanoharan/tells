# Tells Feature Map

User-centric map of Tells features, how to reach each feature, and what proves it works.

| Feature | How to reach it | Accessibility ID / Handle | What proves it works |
| --- | --- | --- | --- |
| Menu bar controls | Click leaf icon in macOS menu bar (`NSStatusItem`) | `MenuBarController` | `MenuBarTests`, `scripts/verify.sh` live launch check |
| Onboarding / Permissions | First launch -> Start Collection, or leaf menu -> Set up / Permissions | `tells.onboarding.continue` | `AppModelTests`, `OnboardingWindowTests` |
| Sprout companion | Floating 96 x 96 pt `NSPanel` (bottom-right on first launch) | `tells.companion.panel` | `CompanionPanelTests`, `SproutSceneTests`, `AppPropertyFuzzTests` |
| Radial menu | Single-click Sprout (drag moves panel without opening) | `tells.radial.item.<id>` | `RadialMenuTests` (1..7 order, edge arc, Esc/outside close) |
| Daily check-in | Leaf menu -> Daily Check-in, or gate in `You vs. your Mac` / `What-if sliders` | `tells.checkin.save` | `CheckInTests` (`PredictionGate` blocks prediction before save) |
| 1. You vs. your Mac | Radial menu -> `youVsMac` | `tells.radial.item.youVsMac` | `YouVsMacTests` (forecast, check-in gate, real & mock) |
| 2. Typing rhythm sound | Radial menu -> `typingSound` | `tells.radial.item.typingSound` | `TypingSoundTests` (audio buffer, `stop()` cleanup, Input Monitoring state) |
| 3. Ghost racer | Radial menu -> `ghostRacer` | `tells.radial.item.ghostRacer` | `GhostRacerTests` (key suppression, paste rejection, `stop()`) |
| 4. What-if sliders | Radial menu -> `whatIf` | `tells.radial.item.whatIf` | `WhatIfTests` (check-in gate, slider range, `Test it` hand-off) |
| 5. Haptic week | Radial menu -> `hapticWeek` | `tells.radial.item.hapticWeek` | `HapticWeekTests` (30-day check-ins, trackpad check, `stop()`) |
| 6. Experiment | Radial menu -> `experiment` | `tells.radial.item.experiment` | `ExperimentTests` (bootstrap CI, 4 changes, `stop()`) |
| 7. In-the-moment nudge | Radial menu -> `nudge` | `tells.radial.item.nudge` | `NudgeTests` (quiet hours, 60-min spacing, `deleteAllData` reset) |
| CSV export | Leaf menu -> Data -> Export CSV | `MenuBarController` | `CSVExportTests` (3 CSVs, no text/bundle IDs) |
| Delete all data | Leaf menu -> Data -> Delete All Data -> confirm | `MenuBarController` | `AppModelTests`, `AppPropertyFuzzTests`, `ExperienceStorage` lint check |
