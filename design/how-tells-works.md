# How Tells works

Start with [TellsApp.swift](../App/Sources/TellsApp.swift). It connects the parts of the app.
Then open [AppModel.swift](../App/Sources/AppModel.swift) and find `live()`.
That function lists the sensors that this version actually uses.

```mermaid
flowchart TD
    Mac["macOS events and timers"] --> Sensors["MacSensors • typing, activity, app changes"]
    Sensors --> Hub["SensorHub • start and stop each sensor"]
    Hub --> RAM["RawEventBuffer • memory only"]
    RAM --> Clock["WindowClock and extractors • five-minute periods"]
    Clock --> Store["SwiftData • local measurements"]
    Store --> Day["DayCloser • daily totals and summaries"]
    Day --> Store
    Store --> Rules["DriftDetector and ScatteredTrigger"]
    Rules --> Model["AppModel • current app state"]
    Model --> Sprout["CompanionPanel and SproutScene"]
    Sprout -->|Click| Menu["RadialMenu"]
    Menu -->|Choose a screen| Insights["InsightsWindow"]
    Store -->|Read measurements| Insights
    Leaf["Leaf menu and permissions"] --> Model
    Model -->|Pause or resume| Hub
    Form["Daily Check-in"] -->|Save scores| Store
```

## Find the part that you see

AppKit manages Mac windows and the menu bar. SwiftUI draws the controls in those windows.
SpriteKit draws and moves Sprout. Each window has a controller that opens and closes it.

| What you see | Where to make a change |
| --- | --- |
| Leaf in the menu bar | [MenuBarController.swift](../App/Sources/MenuBarController.swift) creates the status item and its popover. It shows active sensors, pause controls, size, data actions and Reset Position. |
| Permissions | [OnboardingView.swift](../App/Sources/OnboardingView.swift) draws the buttons and shows the result of Check. [Onboarding.swift](../App/Sources/Onboarding.swift) supplies the settings links and saves the collection choice. |
| Sprout on the desktop | [CompanionPanel.swift](../TellsMac/Sources/CompanionUI/CompanionPanel.swift) owns the floating window, size, drag limits and saved position. [SproutScene.swift](../TellsMac/Sources/CompanionUI/SproutScene.swift) draws the pot, face, stem and leaves. |
| Icons around Sprout | [RadialMenu.swift](../TellsMac/Sources/CompanionUI/RadialMenu.swift) places the icons in a separate transparent window. Find `bubbleLayout` for their positions and `itemContent` for the labels. |
| Daily Check-in | [CheckInWindow.swift](../App/Sources/CheckInWindow.swift) opens the form. [CheckIn.swift](../TellsMac/Sources/CompanionUI/CheckIn.swift) handles the scores for energy, mood and social activity. |
| Seven insight screens | [InsightsWindow.swift](../App/Sources/InsightsWindow.swift) reuses one window. [InsightExperience.swift](../TellsMac/Sources/CompanionUI/InsightExperience.swift) defines how each screen reports its status, builds its view and stops its work. |

**Example.** Click Sprout and select **Rhythm**. The panel sends a click to the menu.
The menu sends the ID `typingSound` to the insights window.
The window stops the previous screen and loads [TypingSound.swift](../TellsMac/Sources/CompanionUI/TypingSound.swift).
[TypingSoundAudio.swift](../TellsMac/Sources/CompanionUI/TypingSoundAudio.swift) makes sound from timing measurements.
The microphone stays off. See the [feature map](feature-map.md) for all seven screens and their tests.

## Follow the data from the Mac

Tells uses three software sensors. A sensor asks macOS for a signal and converts it to a small record.
The app does not read the keyboard electronics directly.

| Signal | How Tells gets it | What Tells measures |
| --- | --- | --- |
| Typing | [KeyEventTap.swift](../TellsMac/Sources/MacSensors/KeyEventTap.swift) listens for key presses and releases through Core Graphics. [KeyboardTimingSensor.swift](../TellsMac/Sources/MacSensors/KeyboardTimingSensor.swift) drops automatic repeats. | Press and release times. The listener reads no key codes or characters. It skips input while the insights window has keyboard focus. |
| Mac activity | [ActivitySource.swift](../TellsMac/Sources/MacSensors/ActivitySource.swift) asks macOS once a second how long it has been since the last input. It also receives sleep and wake signals. | Active time and gaps in use. Keyboard, mouse and trackpad activity share one clock. |
| App changes | [AppActivationSource.swift](../TellsMac/Sources/MacSensors/AppActivationSource.swift) receives app changes from NSWorkspace. [AppSwitchSensor.swift](../TellsMac/Sources/MacSensors/AppSwitchSensor.swift) uses a process number in memory to skip duplicates. | Switch counts and time by broad app category. The sample contains no app name, URL or window title. |

[SensorHub.swift](../TellsMac/Sources/MacSensors/SensorHub.swift) starts each sensor that can run.
It stops collection for a pause, sleep, a closed lid, display sleep, an inactive session or quit.
[ClamshellSource.swift](../TellsMac/Sources/MacSensors/ClamshellSource.swift) uses IOKit to check the lid.
The lid controls collection. It supplies no extra measurement for the model.

**Start Collection** is your choice to run the sensors. Tells remembers that choice and any pause.
**Input Monitoring** is a separate macOS permission for typing times.
Activity and app categories can work without it after you start collection.
**Check** reads the current permission through [PermissionChecking.swift](../TellsMac/Sources/MacSensors/PermissionChecking.swift).
It can retry a sensor during active collection. It cannot grant access or cancel a pause.
Use the leaf menu to see which sensors actually started.

## Follow one typing period

1. Suppose you press two keys 180 milliseconds apart. The sensor sends two press times and the release times.
2. [RawEventBuffer.swift](../TellsCore/Sources/TellsCore/RawEventBuffer.swift) holds the samples in memory.
3. [WindowClock.swift](../TellsCore/Sources/TellsCore/WindowClock.swift) closes each five-minute period. It needs at least 60 seconds of coverage.
4. [KeyboardExtractor.swift](../TellsCore/Sources/TellsCore/KeyboardExtractor.swift) calculates the 180 ms gap. It needs at least 10 qualifying gaps for a median. A gap over two seconds counts as a pause.
5. [SwiftDataFeatureStore.swift](../TellsCore/Sources/TellsCore/SwiftDataFeatureStore.swift) saves numbers such as the key count and median gap. The individual events stay out of the database.
6. [DayCloser.swift](../TellsCore/Sources/TellsCore/DayCloser.swift) combines period records into a daily record and a smaller summary.

The database is `Tells/Tells.store` in the app’s Application Support folder.
Cleanup removes period records, detailed daily records and check-ins older than 30 days.
Daily summaries remain until you delete the data. Settings and some screen state use `UserDefaults`.
[CSV export](../TellsCore/Sources/TellsCore/CSVExport.swift) creates separate files. Delete All Data leaves those files in place.

## What changes Sprout

[AppModel.swift](../App/Sources/AppModel.swift) updates Sprout after a period closes or the system state changes.
[CompanionState.swift](../TellsMac/Sources/CompanionUI/CompanionState.swift) selects the pose.

- A pause or system stop makes Sprout sleep.
- [ScatteredTrigger.swift](../TellsCore/Sources/TellsCore/ScatteredTrigger.swift) checks for at least 10 app switches in a recent period. With history, the count must also exceed the 90th percentile of earlier periods in the last 14 days.
- [DriftDetector.swift](../TellsCore/Sources/TellsCore/DriftDetector.swift) compares typing gaps with earlier days near the same time. With nudges on, sustained changes can put Sprout in the Drifting state.
- The artwork includes a Social pose. The current live sensors do not trigger it. The usual pose is Normal.

**The energy estimate is still a practice calculation.** Find `makeInsightContext()` in AppModel.
It selects [MockModelProvider](../TellsCore/Sources/TellsCore/ModelProvider.swift).
That function uses a fixed formula with a Mac sleep time and late input minutes.
It does not learn from your check-ins. The timing comparisons above already use your local history.
