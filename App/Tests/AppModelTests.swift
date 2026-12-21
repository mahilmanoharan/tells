import AppKit
import CompanionUI
import Foundation
import Synchronization
import Testing
import TellsCore
@testable import Tells

private actor FakeHub: CollectionControlling {
    private(set) var pausedCalls: [Bool] = []
    private(set) var runCount = 0
    func run() async { runCount += 1 }
    func setPaused(_ paused: Bool) async { pausedCalls.append(paused) }
    private(set) var retryCount = 0
    private(set) var clearCount = 0
    var unstarted = false
    func setUnstarted(_ value: Bool) { unstarted = value }
    func retryUnstarted() async { retryCount += 1 }
    func hasUnstartedSensors() async -> Bool { unstarted }
    func clearBufferedData() async { clearCount += 1 }
    nonisolated let suppressCalls = Mutex<[Bool]>([])
    nonisolated func setKeyboardSuppressed(_ value: Bool) { suppressCalls.withLock { $0.append(value) } }

    /// Waits until the hub has seen `count` pause calls.
    func waitForPauseCalls(_ count: Int) async -> [Bool] {
        for _ in 0..<400 where pausedCalls.count < count { try? await Task.sleep(for: .milliseconds(5)) }
        return pausedCalls
    }
}

@MainActor
struct AppModelTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private final class Clock {
        var date: Date
        /// The throwaway defaults suite of the model. It is removed when the test ends.
        let suiteName: String
        init(_ date: Date, suiteName: String = "tells.appmodel.nudge.\(UUID().uuidString)") {
            self.date = date
            self.suiteName = suiteName
        }
        deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
    }

    /// A defaults suite that is removed when the test ends.
    private final class Throwaway {
        let name = "tells.appmodel.test.\(UUID().uuidString)"
        let defaults: UserDefaults
        init() { defaults = UserDefaults(suiteName: name) ?? UserDefaults() }
        deinit { UserDefaults.standard.removePersistentDomain(forName: name) }
    }

    private func makeModel(at date: Date) -> (AppModel, Clock) {
        let clock = Clock(date)
        // A throwaway suite, so no test clears the real nudge keys in the standard defaults.
        let suite = UserDefaults(suiteName: clock.suiteName) ?? .standard
        let nudge = NudgeCoordinator(defaults: suite, calendar: Self.utc, isFullScreen: { false })
        return (AppModel(now: { clock.date }, calendar: Self.utc, nudge: nudge), clock)
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        Self.utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min)) ?? .distantPast
    }

    // DEFAULT: D-076
    @Test func todayChangesAt0000() {
        let (model, clock) = makeModel(at: date(2026, 11, 21, 23, 59))
        #expect(model.today == TellsDay(yyyymmdd: 20261121))
        clock.date = date(2026, 11, 22, 0, 0)
        #expect(model.today == TellsDay(yyyymmdd: 20261122))
        clock.date = date(2026, 11, 22, 1, 0)
        #expect(model.today == TellsDay(yyyymmdd: 20261122))
    }

    @Test func checkInIsOffWithoutAStore() {
        let (model, _) = makeModel(at: date(2026, 11, 22, 9))
        #expect(!model.canCheckIn)
        #expect(model.makeInsightContext() == nil)
        model.store = InMemoryFeatureStore()
        #expect(model.canCheckIn)
    }

    @Test func companionIsHiddenAtStart() {
        #expect(!AppModel().isCompanionVisible)
    }

    @Test func toggleShowsThenHidesCompanion() {
        let model = AppModel()
        model.toggleCompanion()
        #expect(model.isCompanionVisible)
        model.toggleCompanion()
        #expect(!model.isCompanionVisible)
    }

    @Test func visibilityChangeIsReported() {
        let model = AppModel()
        var seen: [Bool] = []
        model.onCompanionVisibilityChange = { seen.append($0) }
        model.toggleCompanion()
        model.toggleCompanion()
        #expect(seen == [true, false])
    }

    @Test func notPausedAtStart() {
        #expect(!AppModel().isPaused)
    }

    @Test func pauseForOneHourEndsAfterOneHour() {
        let start = date(2026, 3, 10, 14)
        let (model, clock) = makeModel(at: start)
        model.pause(for: 3600)
        #expect(model.isPaused)
        clock.date = start.addingTimeInterval(3599)
        #expect(model.isPaused)
        clock.date = start.addingTimeInterval(3600)
        #expect(!model.isPaused)
    }

    @Test func pauseUntilTomorrowEndsAtMidnightNextDay() {
        let (model, clock) = makeModel(at: date(2026, 3, 10, 14))
        model.pauseUntilTomorrow()
        #expect(model.pauseState == .pausedUntil(date(2026, 3, 11, 0)))
        clock.date = date(2026, 3, 10, 23, 59)
        #expect(model.isPaused)
        clock.date = date(2026, 3, 11, 0)
        #expect(!model.isPaused)
    }

    @Test func pauseUntilTomorrowAfterMidnightEndsAtNextMidnight() {
        let (model, _) = makeModel(at: date(2026, 3, 11, 0))
        model.pauseUntilTomorrow()
        #expect(model.pauseState == .pausedUntil(date(2026, 3, 12, 0)))

        let (lateModel, _) = makeModel(at: date(2026, 3, 11, 2))
        lateModel.pauseUntilTomorrow()
        #expect(lateModel.pauseState == .pausedUntil(date(2026, 3, 12, 0)))
    }

    @Test func pauseUntilResumedNeverEnds() {
        let start = date(2026, 3, 10, 14)
        let (model, clock) = makeModel(at: start)
        model.pauseUntilResumed()
        #expect(model.isPaused)
        clock.date = start.addingTimeInterval(86400 * 365)
        #expect(model.isPaused)
    }

    @Test func resumeClearsEveryPause() {
        let (model, _) = makeModel(at: date(2026, 3, 10, 14))
        model.pauseUntilResumed()
        model.resume()
        #expect(!model.isPaused)
        model.pause(for: 3600)
        model.resume()
        #expect(!model.isPaused)
        #expect(model.pauseState == .notPaused)
    }

    @Test func deleteAllDataClearsTheStore() async throws {
        let (model, _) = makeModel(at: date(2026, 11, 21, 10))
        let throwaway = Throwaway()
        let store = InMemoryFeatureStore()
        let day = TellsDay(yyyymmdd: 20261121)
        try await store.save(DailySummary(day: day, values: [:]))
        try await store.save(CheckIn(day: day, savedAt: date(2026, 11, 21, 9), scores: [.energy: 3]))
        model.store = store

        try await model.deleteAllData(defaults: throwaway.defaults)

        #expect(try await store.dailySummaries(day...day).isEmpty)
        #expect(try await store.checkIns(day...day).isEmpty)
    }

    @Test func deleteAllDataClearsTheExperienceState() async throws {
        let (model, _) = makeModel(at: date(2026, 11, 21, 10))
        model.store = InMemoryFeatureStore()
        let name = "tells.appmodel.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("fewerSwitches", forKey: "tells.experiment.change")
        defaults.set(20261122, forKey: "tells.experiment.start")
        defaults.set(3, forKey: "tells.youVsMac.real.you")
        defaults.set(2, forKey: "tells.youVsMac.practice.mac")
        defaults.set(20261121, forKey: "tells.youVsMac.forecastDay")
        defaults.set(4, forKey: "tells.youVsMac.forecastValue")
        model.nudge.setEnabled(false)
        model.nudge.setSensitivity(.high)
        model.nudge.setQuietHours(QuietHours.suggested)
        NudgeSettings(isEnabled: false, sensitivity: .high, quietHours: QuietHours.suggested).save(to: defaults)
        model.nudge.recordDrift(isDrifting: true, now: date(2026, 11, 21, 10), today: model.today)

        try await model.deleteAllData(defaults: defaults)
        #expect(model.nudge.periods(today: model.today).isEmpty)
        #expect(model.nudge.settings == NudgeSettings())
        for key in NudgeSettings.Key.all { #expect(defaults.object(forKey: key) == nil, "\(key)") }

        for key in ["tells.experiment.change", "tells.experiment.start", "tells.youVsMac.real.you",
                    "tells.youVsMac.practice.mac", "tells.youVsMac.forecastDay", "tells.youVsMac.forecastValue"] {
            #expect(defaults.object(forKey: key) == nil, "\(key)")
        }
    }

    @Test func deleteAllDataWithoutAStoreReportsFailure() async throws {
        let (model, _) = makeModel(at: date(2026, 11, 21, 10))
        let throwaway = Throwaway()
        await #expect(throws: (any Error).self) { try await model.deleteAllData(defaults: throwaway.defaults) }
    }

    @Test func pauseAndResumeStopAndStartTheHub() async {
        let hub = FakeHub()
        let model = AppModel(hub: hub)
        model.startCollection()
        #expect(await hub.waitForPauseCalls(1) == [false])
        model.pauseUntilResumed()
        #expect(await hub.waitForPauseCalls(2) == [false, true])
        model.resume()
        #expect(await hub.waitForPauseCalls(3) == [false, true, false])
        model.pause(for: 3600)
        #expect(await hub.waitForPauseCalls(4) == [false, true, false, true])
        #expect(await hub.runCount == 1)
    }

    // D-088: no poll when no sensor waits.
    @Test func permissionPollStopsWhenNoSensorWaits() async {
        let hub = FakeHub()
        let model = AppModel(hub: hub, permissionPollInterval: .milliseconds(10))
        model.startCollection()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await hub.retryCount == 1)   // one check at start, then no timer
        model.stopCollection()
    }

    // D-088: a waiting sensor is retried each interval, never while paused, and again after the resume.
    @Test func permissionPollRunsOnlyWhileASensorWaitsAndNotWhilePaused() async {
        let hub = FakeHub()
        await hub.setUnstarted(true)
        let model = AppModel(hub: hub, permissionPollInterval: .milliseconds(10))
        model.startCollection()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await hub.retryCount > 3)
        model.pauseUntilResumed()
        try? await Task.sleep(for: .milliseconds(50))
        let atPause = await hub.retryCount
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await hub.retryCount == atPause)   // no work while paused (check 8)
        model.resume()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await hub.retryCount > atPause)
        model.stopCollection()
        try? await Task.sleep(for: .milliseconds(50))
        let atStop = await hub.retryCount
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await hub.retryCount == atStop)
    }

    @Test func permissionPollStopsDuringDisplaySleepAndSessionResignAndResumesOnWake() async {
        let hub = FakeHub()
        await hub.setUnstarted(true)
        let model = AppModel(hub: hub, permissionPollInterval: .milliseconds(10))
        model.startCollection()
        defer { model.stopCollection() }

        for _ in 0..<200 where await hub.retryCount < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await hub.retryCount >= 2)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(30))
        let atDisplaySleep = await hub.retryCount
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(await hub.retryCount == atDisplaySleep)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        for _ in 0..<200 where await hub.retryCount <= atDisplaySleep { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await hub.retryCount > atDisplaySleep)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(30))
        let atSessionResign = await hub.retryCount
        try? await Task.sleep(for: .milliseconds(120))
        #expect(await hub.retryCount == atSessionResign)

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        for _ in 0..<200 where await hub.retryCount <= atSessionResign { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await hub.retryCount > atSessionResign)
    }

    @Test func failedStoreOpenSetsTheStartupFailure() {
        struct OpenError: Error {}
        let model = AppModel.live(isTestProcess: false, openStore: { throw OpenError() })
        #expect(model.startupFailure?.hasPrefix("Tells could not open its store") == true)
        #expect(model.store == nil)
        #expect(AppModel.live(isTestProcess: true).startupFailure == nil)
    }

    @Test func stopCollectionCancelsEveryTask() async {
        let model = AppModel(hub: FakeHub())
        model.startCollection()
        #expect(!model.collectionTasks.isEmpty)
        #expect(model.collectionTasks.allSatisfy { !$0.isCancelled })
        model.stopCollection()
        #expect(model.collectionTasks.allSatisfy { $0.isCancelled })
    }

    @Test func timedPauseResumesTheHubAtItsEnd() async {
        let hub = FakeHub()
        let model = AppModel(hub: hub, pauseSleep: { _ in })   // the pause ends at once
        model.startCollection()
        model.pause(for: 3600)
        #expect(await hub.waitForPauseCalls(3) == [false, true, false])
        #expect(model.pauseState == .notPaused)
        model.stopCollection()
    }

    // P2.7 failure case (check 4): no store.
    @Test func exportWithoutAStoreFailsWithAMessage() async {
        let (model, _) = makeModel(at: date(2026, 11, 22, 9))
        let result = await model.exportGateCSV(to: FileManager.default.temporaryDirectory)
        #expect(result == "Export failed: no store.")
    }

    // P2.7 failure case (check 4): a folder that cannot be written.
    @Test func exportToAFolderThatCannotBeWrittenFailsWithAMessage() async {
        let (model, _) = makeModel(at: date(2026, 11, 22, 9))
        model.store = InMemoryFeatureStore()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("none")
        let result = await model.exportGateCSV(to: missing)
        #expect(result.hasPrefix("Export failed:"))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }
}

@MainActor
struct CompanionStateTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let noon = utc.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 12)) ?? .distantPast

    private let switchCount = FeatureName("appswitch.switch_count")!

    private func switchRow(minutesBefore: Double, count: Double) -> FeatureRow {
        let start = Self.noon.addingTimeInterval(-minutesBefore * 60)
        return FeatureRow(sensor: .appswitch, schemaVersion: 1, windowStart: start, utcOffsetMinutes: 0,
                          day: TellsDay(start, calendar: Self.utc), coverageSeconds: 300,
                          values: [switchCount: count])
    }

    private func makeModel() -> (AppModel, InMemoryFeatureStore, StateLog) {
        let model = AppModel(now: { Self.noon }, calendar: Self.utc)
        let store = InMemoryFeatureStore()
        model.store = store
        let log = StateLog()
        model.onCompanionStateChange = { log.states.append($0) }
        return (model, store, log)
    }

    final class StateLog { var states: [CompanionState] = [] }

    @Test func manySwitchesGiveScattered() async throws {
        let (model, store, log) = makeModel()
        try await store.save(switchRow(minutesBefore: 5, count: 15))
        await model.refreshCompanionState()
        #expect(model.companionState == .scattered)
        #expect(log.states == [.scattered])
    }

    @Test func noDataGivesNormalAndNoChange() async {
        let (model, _, log) = makeModel()
        await model.refreshCompanionState()
        #expect(model.companionState == .normal)
        #expect(log.states.isEmpty)
    }

    @Test func pauseGivesAsleepAndResumeGivesTheDataState() async throws {
        let (model, store, _) = makeModel()
        try await store.save(switchRow(minutesBefore: 5, count: 15))
        model.pauseUntilResumed()
        await model.refreshCompanionState()
        #expect(model.companionState == .asleep)
        model.resume()
        await model.refreshCompanionState()
        #expect(model.companionState == .scattered)
    }

    // MARK: real triggers

    private func waitFor(_ state: CompanionState, _ model: AppModel) async -> Bool {
        for _ in 0..<400 where model.companionState != state { try? await Task.sleep(for: .milliseconds(5)) }
        return model.companionState == state
    }

    private func makeRunningModel() throws -> (AppModel, InMemoryFeatureStore, AsyncStream<CollectionEvent>.Continuation) {
        let (closes, signal) = AsyncStream<CollectionEvent>.makeStream()
        let model = AppModel(now: { Self.noon }, calendar: Self.utc, hub: FakeHub(), collectionEvents: closes)
        let store = InMemoryFeatureStore()
        model.store = store
        model.startCollection()
        return (model, store, signal)
    }

    private func post(_ name: Notification.Name) {
        NSWorkspace.shared.notificationCenter.post(name: name, object: nil)
    }

    @Test func aClosedWindowUpdatesTheCompanion() async throws {
        let (model, store, signal) = try makeRunningModel()
        defer { model.stopCollection() }
        try await store.save(switchRow(minutesBefore: 5, count: 15))
        signal.yield(.windowClosed)
        #expect(await waitFor(.scattered, model))
    }

    @Test func pauseGivesAsleepAndResumeGoesBack() async throws {
        let (model, store, _) = try makeRunningModel()
        defer { model.stopCollection() }
        try await store.save(switchRow(minutesBefore: 5, count: 15))
        model.pauseUntilResumed()
        #expect(await waitFor(.asleep, model))
        model.resume()
        #expect(await waitFor(.scattered, model))
    }

    @Test func sleepAndWakeChangeTheCompanion() async throws {
        let (model, _, _) = try makeRunningModel()
        defer { model.stopCollection() }
        post(NSWorkspace.willSleepNotification)
        #expect(await waitFor(.asleep, model))
        post(NSWorkspace.didWakeNotification)
        #expect(await waitFor(.normal, model))
    }

    @Test func displaySleepAndSessionChangeGiveAsleep() async throws {
        let (model, _, _) = try makeRunningModel()
        defer { model.stopCollection() }
        post(NSWorkspace.screensDidSleepNotification)
        #expect(await waitFor(.asleep, model))
        post(NSWorkspace.screensDidWakeNotification)
        #expect(await waitFor(.normal, model))
        post(NSWorkspace.sessionDidResignActiveNotification)
        #expect(await waitFor(.asleep, model))
        post(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(await waitFor(.normal, model))
    }

    @Test func aSlowRefreshCannotOverwriteAsleep() async throws {
        let slow = GatedStore()
        let model = AppModel(now: { Self.noon }, calendar: Self.utc)
        model.store = slow
        try await slow.save(switchRow(minutesBefore: 5, count: 15))
        await slow.closeGate()
        let refresh = Task { await model.refreshCompanionState() }
        await slow.waitUntilBlocked()
        model.pauseUntilResumed()   // the pause comes while the read waits
        #expect(await waitFor(.asleep, model))
        await slow.openGate()
        await refresh.value
        #expect(model.companionState == .asleep)
    }

    /// The older refresh reads old data and waits. The data changes. The newer refresh gives Scattered.
    /// The older one must not set Normal when the gate opens.
    @Test func anOlderRefreshCannotOverwriteANewerOne() async throws {
        let slow = GatedStore()
        let model = AppModel(now: { Self.noon }, calendar: Self.utc)
        model.store = slow
        await slow.closeGate(onlyFirstRead: true)
        let older = Task { await model.refreshCompanionState() }
        await slow.waitUntilBlocked()
        try await slow.save(switchRow(minutesBefore: 5, count: 15))
        let newer = Task { await model.refreshCompanionState() }
        await newer.value
        #expect(model.companionState == .scattered)
        await slow.openGate()
        await older.value
        #expect(model.companionState == .scattered)
    }
}

/// A store whose `appswitch` read waits at a gate. It makes a refresh slow, for the race test.
private actor GatedStore: FeatureStore {
    private let inner = InMemoryFeatureStore()
    private var isClosed = false
    private var isBlocked = false
    private var blocksOnlyFirst = false
    private var waiter: CheckedContinuation<Void, Never>?

    func closeGate(onlyFirstRead: Bool = false) { isClosed = true; blocksOnlyFirst = onlyFirstRead }
    func openGate() { isClosed = false; waiter?.resume(); waiter = nil }
    func waitUntilBlocked() async { while !isBlocked { try? await Task.sleep(for: .milliseconds(2)) } }

    func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] {
        let rows = try await inner.featureRows(sensor, in: interval)
        if sensor == .appswitch, isClosed {
            isBlocked = true
            if blocksOnlyFirst { isClosed = false }   // a later read passes
            await withCheckedContinuation { waiter = $0 }
        }
        return rows
    }
    func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { try await inner.dailyRows(days) }
    func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] { try await inner.dailySummaries(days) }
    func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { try await inner.checkIns(days) }
    func save(_ row: FeatureRow) async throws { try await inner.save(row) }
    func save(_ row: DailyRow) async throws { try await inner.save(row) }
    func save(_ summary: DailySummary) async throws { try await inner.save(summary) }
    func save(_ checkIn: CheckIn) async throws { try await inner.save(checkIn) }
    func deleteExpired(today: TellsDay) async throws { try await inner.deleteExpired(today: today) }
    func deleteAll() async throws { try await inner.deleteAll() }
}

@MainActor
struct NudgeWiringTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let noon = utc.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 12)) ?? .distantPast

    private final class Count { var notices = 0; var accept = true }

    private func keyboardRow(at start: Date, median: Double) -> FeatureRow {
        let values: FeatureVector = [FeatureName("keyboard.key_count"), FeatureName("keyboard.iki_median_ms")]
            .enumerated().reduce(into: [:]) { result, item in
                if let name = item.element { result[name] = [100, median][item.offset] }
            }
        return FeatureRow(sensor: .keyboard, schemaVersion: 1, windowStart: start, utcOffsetMinutes: 0,
                          day: TellsDay(start, calendar: Self.utc), coverageSeconds: 300, values: values)
    }

    /// 3 usable baseline days around 10:00, then 3 slow windows in the last 30 minutes before `reference`.
    private func driftingStore(at reference: Date = Self.noon) async throws -> InMemoryFeatureStore {
        let store = InMemoryFeatureStore()
        for dayOffset in 1...3 {
            let start = Self.noon.addingTimeInterval(-Double(dayOffset) * 86_400 - 2 * 3_600)
            for index in 0..<12 { try await store.save(keyboardRow(at: start.addingTimeInterval(Double(index) * 300), median: 200 + Double(index) * 10)) }
        }
        for index in 0..<3 {
            try await store.save(keyboardRow(at: reference.addingTimeInterval(-Double(25 - index * 5) * 60), median: 1_000))
        }
        return store
    }

    private func makeModel(quiet: QuietHours? = nil, fullScreen: Bool = false, enabled: Bool = true)
        async throws -> (AppModel, Count, UserDefaults, () -> Void) {
        let name = "tells.nudgewiring.test.\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: name))
        let nudge = NudgeCoordinator(defaults: suite, calendar: Self.utc, isFullScreen: { fullScreen })
        nudge.setQuietHours(quiet)
        nudge.setEnabled(enabled)
        let model = AppModel(now: { Self.noon }, calendar: Self.utc, nudge: nudge)
        let store = try await driftingStore()
        model.store = store
        model.driftDetector = DriftDetector(store: store, calendar: Self.utc)
        let count = Count()
        model.onNudgeNotice = { count.notices += 1; return count.accept }
        return (model, count, suite, { suite.removePersistentDomain(forName: name) })
    }

    @Test func aDriftStartShowsDriftingPlaysOneNoticeAndRecordsAPeriod() async throws {
        let (model, count, _, clean) = try await makeModel()
        defer { clean() }
        await model.refreshCompanionState()
        #expect(model.companionState == .drifting)
        #expect(count.notices == 1)
        #expect(model.nudge.periods(today: model.today) == [DriftPeriod(start: Self.noon, end: nil)])
        await model.refreshCompanionState()
        #expect(count.notices == 1)
        #expect(model.nudge.periods(today: model.today).count == 1)
    }

    @Test func quietHoursKeepTheLookButPlayNoNotice() async throws {
        let (model, count, _, clean) = try await makeModel(quiet: QuietHours(startMinute: 11 * 60, endMinute: 13 * 60))
        defer { clean() }
        await model.refreshCompanionState()
        #expect(model.companionState == .drifting)
        #expect(count.notices == 0)
        #expect(model.nudge.periods(today: model.today).count == 1)
    }

    @Test func aFullScreenAppBlocksTheNotice() async throws {
        let (model, count, _, clean) = try await makeModel(fullScreen: true)
        defer { clean() }
        await model.refreshCompanionState()
        #expect(model.companionState == .drifting)
        #expect(count.notices == 0)
    }

    @Test func theSwitchOffHidesTheLookAndTheNoticeAndOnShowsTheLookAtOnce() async throws {
        let (model, count, _, clean) = try await makeModel(enabled: false)
        defer { clean() }
        await model.refreshCompanionState()
        #expect(model.companionState == .normal)
        #expect(count.notices == 0)
        model.nudge.setEnabled(true)
        for _ in 0..<400 where model.companionState != .drifting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.companionState == .drifting)
        #expect(count.notices == 0)   // the drift did not start now, so no notice
    }

    @Test func aNoticeTheCompanionRefusesDoesNotStartTheWait() async throws {
        let (model, count, _, clean) = try await makeModel()
        defer { clean() }
        count.accept = false   // the panel is hidden, paused or Reduce Motion is on
        await model.refreshCompanionState()
        #expect(count.notices == 1)
        #expect(model.nudge.canPlayNotice(now: Self.noon))
    }

    @Test func deleteAllDataResetsTheDetectorSoNoDriftComesBack() async throws {
        let (model, count, _, clean) = try await makeModel()
        defer { clean() }
        await model.refreshCompanionState()
        #expect(model.companionState == .drifting)
        #expect(count.notices == 1)
        let name = "tells.appmodel.del.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await model.deleteAllData(defaults: defaults)
        await model.refreshCompanionState()
        #expect(model.companionState == .normal)
        #expect(model.nudge.periods(today: model.today).isEmpty)
        #expect(count.notices == 1)
    }

    @Test func aPauseShowsAsleepAndPlaysNoNotice() async throws {
        let (model, count, _, clean) = try await makeModel()
        defer { clean() }
        model.pauseUntilResumed()
        await model.refreshCompanionState()
        #expect(model.companionState == .asleep)
        #expect(count.notices == 0)
        #expect(model.nudge.periods(today: model.today).isEmpty)
    }

    @Test func aSensitivityChangeReachesTheDetector() async throws {
        let (model, _, _, clean) = try await makeModel()
        defer { clean() }
        model.nudge.setSensitivity(.low)
        let detector = try #require(model.driftDetector)
        for _ in 0..<400 where await detector.sensitivity != .low { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await detector.sensitivity == .low)
    }

    @Test func deleteAllDataResetsNudgeAndDetectorEvenWhenStoreDeleteThrows() async throws {
        struct Failure: Error {}
        actor FailingDeleteStore: FeatureStore {
            let inner: InMemoryFeatureStore
            init(_ inner: InMemoryFeatureStore) { self.inner = inner }
            func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] {
                try await inner.featureRows(sensor, in: interval)
            }
            func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { try await inner.dailyRows(days) }
            func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] {
                try await inner.dailySummaries(days)
            }
            func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { try await inner.checkIns(days) }
            func save(_ row: FeatureRow) async throws { try await inner.save(row) }
            func save(_ row: DailyRow) async throws { try await inner.save(row) }
            func save(_ summary: DailySummary) async throws { try await inner.save(summary) }
            func save(_ checkIn: CheckIn) async throws { try await inner.save(checkIn) }
            func deleteExpired(today: TellsDay) async throws { try await inner.deleteExpired(today: today) }
            func deleteAll() async throws { throw Failure() }
        }

        let name = "tells.nudgewiring.faildelete.\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let start = Self.noon.addingTimeInterval(-45 * 60)
        var now = start
        let nudge = NudgeCoordinator(defaults: suite, calendar: Self.utc, isFullScreen: { false })
        nudge.setSensitivity(.high)
        let model = AppModel(now: { now }, calendar: Self.utc, nudge: nudge)
        let store = FailingDeleteStore(try await driftingStore(at: start))
        model.store = store
        model.driftDetector = DriftDetector(store: store, sensitivity: .high, calendar: Self.utc)
        let count = Count()
        model.onNudgeNotice = { count.notices += 1; return true }

        // Drifting starts 45 minutes before noon, outside the 30-minute warm-up of a fresh detector.
        await model.refreshCompanionState()
        #expect(model.companionState == .drifting)
        #expect(count.notices == 1)
        #expect(!nudge.canPlayNotice(now: Self.noon))

        now = Self.noon
        nudge.setQuietHours(QuietHours.suggested)
        await #expect(throws: Failure.self) {
            try await model.deleteAllData(defaults: suite)
        }

        #expect(model.nudge.settings == NudgeSettings())
        for key in NudgeSettings.Key.all { #expect(suite.object(forKey: key) == nil, "\(key)") }
        #expect(model.nudge.periods(today: model.today).isEmpty)
        #expect(model.nudge.canPlayNotice(now: Self.noon))
        #expect(model.companionState == .normal)
    }

    @Test func deleteAllDataClearsHubBufferAndWaitsForInFlightRefreshWithoutSettingsRace() async throws {
        let name = "tells.nudgewiring.deletehub.\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }

        let hub = FakeHub()
        let nudge = NudgeCoordinator(defaults: suite, calendar: Self.utc, isFullScreen: { false })
        nudge.setSensitivity(.high)
        let model = AppModel(now: { Self.noon }, calendar: Self.utc, hub: hub, nudge: nudge)

        // Wrap a drifting store in a GatedFeatureStore so an in-flight refresh suspends mid-read while deleteAllData runs.
        let seeded = try await driftingStore()
        let gated = GatedDeleteStore(seeded)
        model.store = gated
        model.driftDetector = DriftDetector(store: gated, sensitivity: .high, calendar: Self.utc)

        await gated.blockNextAppSwitchRead()
        let inFlight = Task { await model.refreshCompanionState() }
        await gated.waitUntilBlocked()

        // While the older refresh is suspended, deleteAllData must wait for it, clear the hub buffer,
        // suppress settings-change refreshes during reset, and leave a clean .normal state.
        let deleteTask = Task { try await model.deleteAllData(defaults: suite) }
        try await Task.sleep(for: .milliseconds(20))
        await gated.openGate()
        try await deleteTask.value
        await inFlight.value

        #expect(await hub.clearCount == 1)
        #expect(model.companionState == .normal)
        #expect(model.nudge.settings == NudgeSettings())
        #expect(model.nudge.periods(today: model.today).isEmpty)
    }

    private actor GatedDeleteStore: FeatureStore {
        private let inner: InMemoryFeatureStore
        private var shouldBlock = false
        private var isBlocked = false
        private var waiter: CheckedContinuation<Void, Never>?

        init(_ inner: InMemoryFeatureStore) { self.inner = inner }

        func blockNextAppSwitchRead() { shouldBlock = true }
        func waitUntilBlocked() async { while !isBlocked { try? await Task.sleep(for: .milliseconds(2)) } }
        func openGate() { shouldBlock = false; waiter?.resume(); waiter = nil }

        func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] {
            let rows = try await inner.featureRows(sensor, in: interval)
            if sensor == .appswitch, shouldBlock {
                shouldBlock = false
                isBlocked = true
                await withCheckedContinuation { waiter = $0 }
            }
            return rows
        }
        func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { try await inner.dailyRows(days) }
        func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] { try await inner.dailySummaries(days) }
        func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { try await inner.checkIns(days) }
        func save(_ row: FeatureRow) async throws { try await inner.save(row) }
        func save(_ row: DailyRow) async throws { try await inner.save(row) }
        func save(_ summary: DailySummary) async throws { try await inner.save(summary) }
        func save(_ checkIn: CheckIn) async throws { try await inner.save(checkIn) }
        func deleteExpired(today: TellsDay) async throws { try await inner.deleteExpired(today: today) }
        func deleteAll() async throws { try await inner.deleteAll() }
    }
}

extension AppModelTests {
    @Test func startupRequiresConsentAndRestoresPauses() async {
        let suite = Throwaway()
        let clock = Clock(date(2026, 11, 21, 10))
        func launch() -> AppModel {
            AppModel(now: { clock.date }, calendar: Self.utc,
                     firstStartStore: UserDefaultsFirstStartStore(defaults: suite.defaults))
        }
        let model = launch()
        #expect(model.isPaused)
        model.resume()
        #expect(!launch().isPaused)
        model.pauseUntilResumed()
        #expect(launch().pauseState == .pausedUntilResumed)
        model.pause(for: 3600)
        #expect(launch().pauseState == .pausedUntil(date(2026, 11, 21, 11)))
        clock.date = date(2026, 11, 21, 11)
        #expect(!launch().isPaused)
        model.pauseUntilTomorrow()
        #expect(launch().pauseState == .pausedUntil(date(2026, 11, 22, 0)))
        model.resume()
        #expect(!launch().isPaused)
    }

    @Test func yesterdayFormCannotReplaceAnEarlierCheckIn() async throws {
        let (model, clock) = makeModel(at: date(2026, 11, 21, 23, 58))
        let store = InMemoryFeatureStore()
        model.store = store
        let original = CheckIn(day: model.today, savedAt: clock.date, scores: [.energy: 4])
        try await store.save(original)
        let form = CheckInModel(context: try #require(model.makeInsightContext()), now: { clock.date })
        form.select(2, for: .energy)
        clock.date = date(2026, 11, 22, 0, 1)
        await form.save()
        #expect(!form.isSaved)
        #expect(try await store.checkIns(original.day...model.today) == [original])
    }

    @Test func coverageCountsOverlappingPartialIntervalsOnce() async throws {
        let (model, clock) = makeModel(at: date(2026, 11, 21, 10))
        let store = InMemoryFeatureStore()
        model.store = store
        for (sensor, offset) in [(SensorID.activity, -120.0), (.keyboard, -90), (.appswitch, -60)] {
            try await store.save(FeatureRow(sensor: sensor, schemaVersion: 1,
                windowStart: clock.date.addingTimeInterval(offset), utcOffsetMinutes: 0,
                day: model.today, coverageSeconds: 60, values: [:]))
        }
        await model.refreshCompanionState()
        let menu = MenuBarController(model: model, installStatusItem: false)
        #expect(menu.trackedSummaryText == "2m tracked today")
    }
}

extension AppModelTests {
    @Test func deleteInvalidatesOpenForms() async throws {
        let suite = Throwaway()
        let (model, _) = makeModel(at: date(2026, 11, 21, 10))
        let store = InMemoryFeatureStore()
        model.store = store
        let form = CheckInModel(context: try #require(model.makeInsightContext()))
        form.select(3, for: .mood)
        try await model.deleteAllData(defaults: suite.defaults)
        await form.save()
        #expect(form.saveFailed)
        #expect(try await store.checkIns(model.today...model.today).isEmpty)
    }

    @Test func menuReportsPartialCollectionAndStorageFailure() async throws {
        let (events, signal) = AsyncStream<CollectionEvent>.makeStream()
        let model = AppModel(hub: FakeHub(), collectionEvents: events)
        model.store = InMemoryFeatureStore()
        let menu = MenuBarController(model: model, installStatusItem: false)
        model.startCollection()
        defer { model.stopCollection() }
        signal.yield(.active([.activity, .appswitch]))
        for _ in 0..<100 where model.activeSensors.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(menu.sensorSummary == "Mac activity, app categories")
        #expect(menu.statusSummaryTitle == "Typing off")
        signal.yield(.failure("Write failed"))
        for _ in 0..<100 where model.collectionFailure == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(menu.statusSummaryTitle == "Storage error")
        #expect(menu.statusButtonTitle == " !")
    }
}
