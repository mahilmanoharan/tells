# Tells

A little plant named Sprout lives on your Mac's desktop. Tells watches *how* you use your Mac (typing rhythm, idle gaps, app switching) and never *what* you do. Sprout compares recent activity with earlier periods. The energy estimate still uses a practice formula.

Everything stays on your Mac. No keys, no text, no URLs, no window titles, no network.

[Follow a click, a key press and a five-minute period through the code](design/how-tells-works.md).

## Where it's at

| Stage | What it is | Status |
| --- | --- | --- |
| 0. Design | Spec, privacy rules, companion design | done |
| 1. Skeleton | App, packages, tests, menu bar | done |
| 2. Sensors | Typing timing, activity, app switches → 5‑min feature rows, daily check-in, export | done |
| 3. Model | Train the personal model (needs ~14 days of your data) | waiting on data |
| 4. Companion | Sprout's moods, radial menu, insight screens | Sprout, moods, click menu and all 7 insight screens done |
| 5. More sensors | Extra Mac hardware signals | later |
| 6. iPhone-ready | Make the core run on iOS | later |

**Latest:** last screen done: "In-the-moment nudge". When your typing rhythm drifts from your usual, Sprout changes its look and does a short wiggle, at most once an hour. The screen has an on/off switch, a sensitivity setting, quiet hours and a timeline of today's drift. That is all 7 screens.

## Find Sprout

Open the leaf menu and select **Reset Position**. Sprout appears at the lower right of the main display. Near a screen edge, the menu shows one item per row.

## Collection and privacy

Select **Start Collection** to start the sensors. This step also applies when you first update from a version without this setting. If you select **Not now**, use **Set up** in the leaf menu later.

- Select **Check** to see the current permission and the next step. **Reveal App** locates this copy if macOS needs permission.
- Input Monitoring is optional. Without it, Tells can still measure Mac activity and changes of app category after you start collection.
- Use the leaf menu to check the active sensors and the end time of the last saved period. A pause stays in effect after a restart.
- Use **Daily Check-in** to edit today's scores. If the date changes, reopen the form.
- **Data > Export CSV** makes a new folder for each export. Select a private folder that does not sync. **Delete All Data** cannot remove files that you exported.

The next project checks are the 72-hour run and 14 days of check-ins. The current energy estimate uses a practice formula.

## Run Tells

For daily use, open the installed Tells app in Applications. If you need to check the copy, select **Permissions** in the leaf menu. Use **Check** and then **Reveal App** when access is missing.

## Build and test from source

Xcode creates a development copy of Tells when you run the scheme. Quit the installed app before you run that copy.

```sh
brew install xcodegen
xcodegen generate
open Tells.xcodeproj      # run the Tells scheme
```

- Run `scripts/test.sh` for the test suite and the iOS build check.
- Run `scripts/verify.sh` to include Thread Sanitizer and a brief launch check. The preview has a separate app ID. The script stops only its own preview.

Both scripts remove their temporary Mac app builds on exit. The text logs stay in `.build/test-logs/`.

## Layout

- `TellsCore/`: pure Swift: feature math, storage, model plumbing (macOS + iOS)
- `TellsMac/`: Mac sensors and the Sprout companion
- `App/`: the menu-bar app itself
- `tasks/`, `STATE.md`, `DEFAULTS.md`, `DECISIONS.md`: how the agents plan and track the build
