import AppKit
import CompanionUI
import Foundation
import MacSensors
import Observation
import TellsCore

/// How long Tells is paused.
enum PauseState: Codable, Equatable {
    case notPaused
    case pausedUntil(Date)
    case pausedUntilResumed
}

enum CollectionEvent: Sendable {
    case windowClosed
    case active(Set<SensorID>)
    case failure(String)
}

enum DataOperationError: LocalizedError {
    case unavailable, busy

    var errorDescription: String? {
        switch self {
        case .unavailable: "The store is unavailable. Reopen Tells and try again."
        case .busy: "A data operation is in progress. Try again."
        }
    }
}

/// What `AppModel` needs from the sensor hub. A fake replaces it in tests.
protocol CollectionControlling: Sendable {
    func run() async
    func setPaused(_ paused: Bool) async
    func retryUnstarted() async
    /// True while a sensor is not started, for example for a missing permission.
    func hasUnstartedSensors() async -> Bool
    /// Discards any raw samples buffered in the current unclosed window.
    func clearBufferedData() async
    /// D-026: not async, so the calls from the main thread keep their order.
    func setKeyboardSuppressed(_ value: Bool)
}

extension SensorHub: CollectionControlling {}

/// The one app state object. The app makes it one time (SPEC.md 1.3).
@Observable
@MainActor
final class AppModel {
    // DEFAULT: D-109
    var isCompanionVisible = false {
        didSet { onCompanionVisibilityChange?(isCompanionVisible) }
    }
    // DEFAULT: D-110
    var companionSize = CompanionSize.medium {
        didSet { onCompanionSizeChange?(companionSize) }
    }
    private(set) var pauseState = PauseState.notPaused

    /// The app sets this to show or hide the companion panel.
    @ObservationIgnored var onCompanionVisibilityChange: ((Bool) -> Void)?
    @ObservationIgnored var onResetCompanionPosition: (() -> Void)?
    /// The app sets this to resize the companion panel.
    @ObservationIgnored var onCompanionSizeChange: ((CompanionSize) -> Void)?

    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar

    @ObservationIgnored private let permissions: PermissionChecking
    @ObservationIgnored private let firstStartStore: FirstStartStore?
    @ObservationIgnored private let registeredPermissions: [PermissionKind]
    private(set) var permissionStatuses: [PermissionKind: PermissionStatus] = [:]

    /// The store for all saved features. nil in tests, and when the store file cannot open.
    @ObservationIgnored var store: (any FeatureStore)?

    /// A short sentence when collection could not start. nil when it runs or when nothing was asked to run.
    var startupFailure: String?

    @ObservationIgnored private let hub: (any CollectionControlling)?
    @ObservationIgnored private let dayCloser: DayCloser?
    @ObservationIgnored private var pauseSignals: AsyncStream<Bool>.Continuation?
    @ObservationIgnored private var pauseTimer: Task<Void, Never>?
    @ObservationIgnored private(set) var collectionTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var terminateObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var permissionPoll: Task<Void, Never>?
    @ObservationIgnored private var pollObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    @ObservationIgnored private let permissionPollInterval: Duration
    @ObservationIgnored private let pauseSleep: @Sendable (TimeInterval) async throws -> Void

    /// The state that the companion shows (SPEC.md Section 5). It follows today's data.
    private(set) var companionState = CompanionState.normal

    /// The app sets this to move the companion to a new state.
    @ObservationIgnored var onCompanionStateChange: ((CompanionState) -> Void)?

    @ObservationIgnored var driftDetector: DriftDetector?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var latestRefresh: Task<Void, Never>?
    @ObservationIgnored private var isResetting = false

    /// The nudge settings, today's drift periods and the notice limit (design/experiences.md Section 9).
    @ObservationIgnored let nudge: NudgeCoordinator

    /// The app sets this to play the notice motion of the companion. The model calls it for a drift start only.
    /// It returns true if the companion played it. Only then the 60 minute wait starts (D-105).
    @ObservationIgnored var onNudgeNotice: (() -> Bool)?
    @ObservationIgnored private var systemStops: Set<SystemStop> = []
    @ObservationIgnored private let collectionEvents: AsyncStream<CollectionEvent>?
    @ObservationIgnored private var companionObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    /// The reasons that show Asleep besides the user pause (D-038, D-047).
    private enum SystemStop: Hashable { case sleep, display, session }

    /// The app sets this to open the onboarding window.
    @ObservationIgnored var onShowOnboarding: (() -> Void)?

    /// The app sets this to open the check-in window.
    @ObservationIgnored var onShowCheckIn: (() -> Void)?

    /// Fired when menu-bar-visible collection or permission state changes.
    @ObservationIgnored var onStatusChange: (() -> Void)?

    private(set) var needsStart = false
    private(set) var activeSensors: Set<SensorID> = []
    private(set) var collectionFailure: String?
    private(set) var trackedSeconds: TimeInterval = 0
    private(set) var lastSavedEnd: Date?
    @ObservationIgnored var onDataReset: (() -> Void)?
    @ObservationIgnored private var dataGeneration = 0
    private var isExporting = false
    @ObservationIgnored private var savingCheckIn = false

    /// `registeredPermissions` lists the permissions that the registered sensors need.
    init(
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current,
        permissions: PermissionChecking = SystemPermissions(),
        firstStartStore: FirstStartStore? = nil,
        registeredPermissions: [PermissionKind] = [.inputMonitoring], // Phase 1/2: only `keyboard`
        hub: (any CollectionControlling)? = nil,
        dayCloser: DayCloser? = nil,
        collectionEvents: AsyncStream<CollectionEvent>? = nil,
        pauseSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        permissionPollInterval: Duration = .seconds(30),   // DEFAULT: D-088
        nudge: NudgeCoordinator? = nil
    ) {
        self.nudge = nudge ?? NudgeCoordinator()
        self.permissionPollInterval = permissionPollInterval
        self.pauseSleep = pauseSleep
        self.hub = hub
        self.dayCloser = dayCloser
        self.collectionEvents = collectionEvents
        self.now = now
        self.calendar = calendar
        self.permissions = permissions
        self.firstStartStore = firstStartStore
        self.registeredPermissions = registeredPermissions
        refreshPermissions()
        self.nudge.onSettingsChange = { [weak self] in self?.nudgeSettingsChanged() }
        if let firstStartStore {
            let saved = firstStartStore.collectionState
            needsStart = saved == nil
            pauseState = saved ?? .pausedUntilResumed
            if case .pausedUntil(let end) = pauseState {
                setPauseState(end > now() ? .pausedUntil(end) : .notPaused)
            }
        }
    }

    /// A settings change applies at once: the detector gets the sensitivity, and the companion look follows the switch.
    private func nudgeSettingsChanged() {
        guard !isResetting else { return }
        Task { [weak self] in
            guard let self, !self.isResetting else { return }
            await driftDetector?.setSensitivity(nudge.settings.sensitivity)
            await refreshCompanionState()
        }
    }

    /// The one set of Phase 2 collection objects: one store, one buffer, one clock, one hub, one day closer.
    /// The app calls this once. Tests and the test host get a model without collection.
    // DEFAULT: D-081
    static func live(
        isTestProcess: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil,
        openStore: () throws -> SwiftDataFeatureStore = { try SwiftDataFeatureStore.open() }
    ) -> AppModel {
        guard !isTestProcess else { return AppModel() }
        do {
            let store = try openStore()
            let extractors: [any FeatureExtractor] = [KeyboardExtractor(), ActivityExtractor(), AppSwitchExtractor()]
            let buffer = RawEventBuffer()
            let (events, signal) = AsyncStream<CollectionEvent>.makeStream()
            let clock = WindowClock(buffer: buffer, extractors: extractors, store: store,
                                    onSaveFailure: { _ in signal.yield(.failure("Tells could not save a time period.")) },
                                    onWindowClosed: { _ in signal.yield(.windowClosed) })
            let hub = SensorHub(sensors: [KeyboardTimingSensor(), ActivitySensor(), AppSwitchSensor()],
                                buffer: buffer, clock: clock, onActiveSensors: { signal.yield(.active($0)) })
            let closer = DayCloser(extractors: extractors, store: store, clock: clock,
                                   onFailure: { _ in signal.yield(.failure("Daily storage or cleanup failed.")) })
            let model = AppModel(calendar: .autoupdatingCurrent, firstStartStore: UserDefaultsFirstStartStore(),
                                 hub: hub, dayCloser: closer, collectionEvents: events)
            model.store = store
            model.driftDetector = DriftDetector(store: store, sensitivity: model.nudge.settings.sensitivity)
            return model
        } catch {
            let model = AppModel()
            model.startupFailure = "Tells could not open its store: \(error.localizedDescription)"
            return model
        }
    }

    /// Starts the sensors, the day closer and the permission watch. Call it once.
    func startCollection() {
        guard collectionTasks.isEmpty, let hub else { return }
        let (signals, continuation) = AsyncStream<Bool>.makeStream()
        pauseSignals = continuation
        collectionTasks = [
            // Set the initial pause before run can start a sensor. Preserve later changes in order.
            Task {
                var started = false
                for await paused in signals {
                    await hub.setPaused(paused)
                    if !started {
                        await hub.run()
                        started = true
                    }
                }
            },
            Task { [dayCloser] in await dayCloser?.start() },
        ]
        if let collectionEvents {
            collectionTasks.append(Task { [weak self] in
                for await event in collectionEvents {
                    guard let self else { return }
                    switch event {
                    case .active(let sensors):
                        activeSensors = sensors
                    case .failure(let message):
                        collectionFailure = message
                    case .windowClosed:
                        ExperienceStorage.purgeStaleState(today: today)
                        await refreshCompanionState()
                    }
                    onStatusChange?()
                }
            })
        }
        observeCompanionTriggers()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopCollection() }
        }
        observePermissionTriggers()
        sendPause()   // also starts the permission poll
    }

    /// The companion reads the sleep, display and session events itself, as the sensor hub does (D-038).
    private func observeCompanionTriggers() {
        let workspace = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, SystemStop, Bool)] = [
            (NSWorkspace.willSleepNotification, .sleep, true), (NSWorkspace.didWakeNotification, .sleep, false),
            (NSWorkspace.screensDidSleepNotification, .display, true), (NSWorkspace.screensDidWakeNotification, .display, false),
            (NSWorkspace.sessionDidResignActiveNotification, .session, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .session, false),
        ]
        companionObservers = pairs.map { name, stop, isStopped in
            (workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSystemStop(stop, isStopped) }
            })
        }
    }

    private func setSystemStop(_ stop: SystemStop, _ isStopped: Bool) {
        let wasEmpty = systemStops.isEmpty
        if isStopped { systemStops.insert(stop) } else { systemStops.remove(stop) }
        if !systemStops.isEmpty {
            cancelPermissionPoll()
        } else if !wasEmpty {
            updatePermissionPoll(firstCheckAfterInterval: true)
        }
        Task { await refreshCompanionState() }
    }

    /// Picks the companion state from the pause, the system stops and today's rows. The app calls it
    /// after each window closes, and on pause, resume, sleep and wake. It reads no check-in (SPEC.md 2.6).
    // DEFAULT: D-092
    func refreshCompanionState() async {
        refreshGeneration += 1
        let mine = refreshGeneration
        let task = Task { await performRefresh(generation: mine) }
        latestRefresh = task
        await task.value
        // An older call returns only after the newer ones end, so its caller sees the final state.
        var seen = task
        while let newest = latestRefresh, newest != seen {
            await newest.value
            seen = newest
        }
    }

    private func performRefresh(generation mine: Int) async {
        guard !isResetting else { return }
        let time = now()
        var signals = CompanionSignals(asleep: isPaused || !systemStops.isEmpty)
        var detectorDrifting: Bool?
        if !signals.asleep, let store {
            let dayStart = calendar.startOfDay(for: time)
            if dayStart <= time {
                do {
                    let rows = try await store.featureRows(nil, in: DateInterval(start: dayStart, end: time))
                    guard mine == refreshGeneration, !isResetting else { return }
                    // The store returns rows in time order. Count overlapping sensors only once.
                    var end = dayStart
                    var seconds = 0.0
                    for row in rows where row.day == today {
                        let next = min(time, row.windowStart.addingTimeInterval(row.coverageSeconds))
                        seconds += max(0, next.timeIntervalSince(max(row.windowStart, end)))
                        end = max(end, next)
                    }
                    trackedSeconds = seconds
                    lastSavedEnd = seconds > 0 ? end : nil
                } catch {
                    guard mine == refreshGeneration, !isResetting else { return }
                    collectionFailure = "Tells could not read today’s records."
                }
            }
            if let driftDetector {
                let drifting = await driftDetector.update(now: time) == .drifting
                detectorDrifting = drifting
                // The switch off hides the Drifting look (design/experiences.md Section 9). DEFAULT: D-103
                signals.drifting = drifting && nudge.settings.isEnabled
            }
            // DEFAULT: D-091
            let from = time.addingTimeInterval(-Double(ScatteredTrigger.historyDays + 1) * 86_400)
            let rows = (try? await store.featureRows(.appswitch, in: DateInterval(start: from, end: time))) ?? []
            signals.scattered = ScatteredTrigger.isScattered(rows: rows, now: time, today: today)
        }
        // A newer refresh has started while the reads waited. Only the newest result is applied.
        guard mine == refreshGeneration, !isResetting else { return }
        // A pause or stop may have come while the reads waited. Asleep must win.
        if isPaused || !systemStops.isEmpty {
            signals = CompanionSignals(asleep: true)
            detectorDrifting = nil
        }
        setCompanionState(CompanionStateRule.state(for: signals))
        onStatusChange?()
        if let detectorDrifting { noteDrift(detectorDrifting, at: time) }
    }

    /// Records the drift period. At a drift start the notice motion plays, if the companion shows Drifting
    /// and the nudge rules allow it (design/experiences.md Section 9).
    private func noteDrift(_ drifting: Bool, at time: Date) {
        let started = nudge.recordDrift(isDrifting: drifting, now: time, today: today)
        guard started, companionState == .drifting, nudge.canPlayNotice(now: time) else { return }
        if onNudgeNotice?() == true { nudge.markNoticePlayed(at: time) }
    }

    private func setCompanionState(_ state: CompanionState) {
        guard state != companionState else { return }
        companionState = state
        onCompanionStateChange?(state)
    }

    /// A sensor with a missing permission starts after the grant, without a restart (D-080).
    /// The app checks when it becomes active and when the Mac wakes. While a sensor waits, it checks each 30 s.
    /// No check runs while the app is paused, while the Mac sleeps, or when no sensor waits (check 8).
    // DEFAULT: D-088
    private func observePermissionTriggers() {
        let app = NotificationCenter.default
        pollObservers = [
            (app, app.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePermissionPoll() }
            }),
        ]
    }

    /// Starts the check loop again. It ends by itself when no sensor waits, and it never runs while paused or stopped.
    func updatePermissionPoll(firstCheckAfterInterval: Bool = false) {
        permissionPoll?.cancel()
        permissionPoll = nil
        guard let hub, !collectionTasks.isEmpty, pauseState == .notPaused, systemStops.isEmpty else { return }
        let interval = permissionPollInterval
        permissionPoll = Task { [weak self] in
            var delay = firstCheckAfterInterval
            while !Task.isCancelled {
                if delay {
                    do { try await Task.sleep(for: interval, tolerance: interval / 3) } catch { return }
                }
                delay = true
                guard let self, !Task.isCancelled, self.pauseState == .notPaused, self.systemStops.isEmpty else { return }
                self.refreshPermissions()
                await hub.retryUnstarted()
                guard await hub.hasUnstartedSensors() else { return }
            }
        }
    }

    private func cancelPermissionPoll() {
        permissionPoll?.cancel()
        permissionPoll = nil
    }

    /// Cancels the poll and the pause timer, and ends the pause signals. The hub stops itself on quit.
    func stopCollection() {
        collectionTasks.forEach { $0.cancel() }
        cancelPermissionPoll()
        for (center, token) in pollObservers { center.removeObserver(token) }
        pollObservers = []
        for (center, token) in companionObservers { center.removeObserver(token) }
        companionObservers = []
        pauseTimer?.cancel()
        pauseTimer = nil
        pauseSignals?.finish()
        pauseSignals = nil
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
        Task { [dayCloser] in await dayCloser?.stop() }
    }

    var permissionRows: [PermissionRow] {
        registeredPermissions.map { kind in
            PermissionRow(
                kind: kind,
                sentence: PermissionInfo.sentence(for: kind),
                status: permissionStatuses[kind] ?? .notAsked,
                settingsURL: PermissionInfo.settingsURL(for: kind)
            )
        }
    }

    var keyboardAvailability: SensorAvailability {
        switch permissionStatuses[.inputMonitoring] ?? .notAsked {
        case .granted: .available
        case .denied: .permissionDenied(.inputMonitoring)
        case .notAsked: .permissionNotAsked(.inputMonitoring)
        }
    }

    func refreshPermissions() {
        var changed = false
        for kind in PermissionKind.allCases {
            let status = permissions.status(of: kind)
            if permissionStatuses[kind] != status {
                permissionStatuses[kind] = status
                changed = true
            }
        }
        if changed { onStatusChange?() }
    }

    /// Re-reads permissions now and retries any unstarted sensors immediately when access was granted.
    func checkPermissionsNow() {
        refreshPermissions()
        guard let hub, !collectionTasks.isEmpty, pauseState == .notPaused, systemStops.isEmpty else { return }
        Task { [weak self] in
            await hub.retryUnstarted()
            await self?.refreshCompanionState()
        }
    }

    /// Opens the onboarding window on the first start only.
    func showOnboardingIfFirstStart() {
        guard let firstStartStore, !firstStartStore.onboardingShown else { return }
        firstStartStore.onboardingShown = true
        onShowOnboarding?()
    }

    /// The check-in needs the store. Until P2.8 sets it, the menu item is off.
    var canCheckIn: Bool { store != nil }

    func showCheckIn() {
        onShowCheckIn?()
    }

    /// The CSV export needs the store. Until P2.8 sets it, the menu item is off.
    var canExport: Bool { store != nil && !isExporting && !isResetting }

    /// Writes the 3 gate CSV files for the last 30 days into `folder`. Returns one short result line.
    // DEFAULT: D-078
    func exportGateCSV(to folder: URL) async -> String {
        guard let store else { return "Export failed: no store." }
        guard canExport else { return "Export failed. A data operation is in progress." }
        isExporting = true
        defer { isExporting = false }
        do {
            let urls = try await CSVExport.exportAll(from: store, days: today.adding(days: -29)...today, to: folder)
            let name = urls.first?.deletingLastPathComponent().lastPathComponent ?? ""
            return "Exported \(urls.count) files to \(name)."
        } catch {
            return "Export failed: \(error.localizedDescription)"
        }
    }

    /// The Tells day starts at 00:00 midnight (DEC-19).
    // DEFAULT: D-076
    var today: TellsDay {
        TellsDay.activeDay(at: now(), calendar: calendar)
    }

    /// The context for the check-in view. nil until P2.8 sets `store`.
    func makeInsightContext() -> InsightContext? {
        guard let store else { return nil }
        let generation = dataGeneration
        return InsightContext(store: store, model: MockModelProvider(), today: today) { [weak self] checkIn in
            guard let self else { throw DataOperationError.unavailable }
            try await self.saveCurrentCheckIn(checkIn, generation: generation)
        }
    }

    private func saveCurrentCheckIn(_ checkIn: CheckIn, generation: Int) async throws {
        guard let store, !isResetting, generation == dataGeneration else { throw DataOperationError.unavailable }
        guard checkIn.day == today else { throw CheckInError.dayChanged }
        guard !savingCheckIn else { throw CheckInError.changedElsewhere }
        savingCheckIn = true
        defer { savingCheckIn = false }
        try await store.save(checkIn)
    }

    func showOnboarding() {
        onShowOnboarding?()
    }

    /// The only place where a permission request starts. The user clicks the button.
    func requestPermission(_ kind: PermissionKind) {
        permissions.request(kind)
        refreshPermissions()
    }

    var openSettings: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var revealAppInFinder: () -> Void = { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }

    func revealApp() {
        revealAppInFinder()
    }

    func performAction(for kind: PermissionKind) {
        switch permissionStatuses[kind] ?? .notAsked {
        case .notAsked: requestPermission(kind)
        case .denied: openSettings(PermissionInfo.settingsURL(for: kind))
        case .granted: break
        }
    }

    var isPaused: Bool {
        switch pauseState {
        case .notPaused: false
        case .pausedUntil(let end): now() < end
        case .pausedUntilResumed: true
        }
    }

    /// The insights window is the key window: the keyboard sensor drops key events (D-026).
    func setInsightsWindowIsKey(_ isKey: Bool) {
        hub?.setKeyboardSuppressed(isKey)
    }

    func toggleCompanion() {
        isCompanionVisible.toggle()
    }

    // DEFAULT: D-115
    func resetCompanionPosition() {
        if !isCompanionVisible { isCompanionVisible = true }
        onResetCompanionPosition?()
    }

    func setCompanionSize(_ size: CompanionSize) {
        companionSize = size
    }

    func pause(for duration: TimeInterval) {
        setPauseState(.pausedUntil(now().addingTimeInterval(duration)))
    }

    /// Sets the state and tells the hub. A timed pause resumes by itself at its end.
    private func setPauseState(_ state: PauseState) {
        guard !needsStart || state == .notPaused else { return }
        needsStart = false
        firstStartStore?.collectionState = state
        pauseState = state
        pauseTimer?.cancel()
        pauseTimer = nil
        if case .pausedUntil(let end) = state {
            let sleep = pauseSleep
            pauseTimer = Task { [weak self, now] in
                do { try await sleep(max(0, end.timeIntervalSince(now()))) } catch { return }
                self?.pauseEnded(at: end)
            }
        }
        sendPause()
    }

    private func pauseEnded(at end: Date) {
        guard pauseState == .pausedUntil(end) else { return }
        setPauseState(.notPaused)
    }

    private func sendPause() {
        pauseSignals?.yield(pauseState != .notPaused)
        onStatusChange?()
        updatePermissionPoll()
        Task { await refreshCompanionState() }
    }

    /// Ends at the next local 00:00 midnight, the day boundary of DEC-19.
    func pauseUntilTomorrow() {
        // DEFAULT: D-056
        setPauseState(.pausedUntil(TellsDay.nextBoundary(after: now(), calendar: calendar)))
    }

    /// Deletes all saved data, including the daily summaries (SPEC.md 4.3). The caller asks the user first.
    func deleteAllData(defaults: UserDefaults = .standard) async throws {
        guard let store else { throw DataOperationError.unavailable }
        guard !isResetting, !isExporting, !savingCheckIn else { throw DataOperationError.busy }
        isResetting = true
        dataGeneration += 1
        onDataReset?()
        defer { isResetting = false }
        let deleteError: (any Error)?
        do {
            refreshGeneration += 1
            await latestRefresh?.value
            await dayCloser?.stop()
            await hub?.clearBufferedData()
            ExperienceStorage.clearAll(defaults: defaults)
            // The nudge state and the detector go before the store delete, so a failed delete keeps no old drift.
            // The detector keeps its state, streaks and cursor from the rows, so a new one starts clean.
            nudge.resetAll(defaults: defaults)
            if driftDetector != nil { driftDetector = DriftDetector(store: store, calendar: calendar) }
            try await store.deleteAll()
            trackedSeconds = 0
            lastSavedEnd = nil
            collectionFailure = nil
            deleteError = nil
        } catch {
            deleteError = error
        }
        if !collectionTasks.isEmpty { await dayCloser?.start() }
        isResetting = false
        await refreshCompanionState()
        if let deleteError { throw deleteError }
    }

    func pauseUntilResumed() {
        setPauseState(.pausedUntilResumed)
    }

    func resume() {
        setPauseState(.notPaused)
    }
}
