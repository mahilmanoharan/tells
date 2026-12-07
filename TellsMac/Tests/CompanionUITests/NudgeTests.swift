import Foundation
import SwiftUI
import Testing
@testable import CompanionUI
import TellsCore

/// A model that is not a mock. It counts the predictions, because this experience must ask for none.
private struct RealModel: ModelProvider {
    let target: CheckInItem = .energy
    let featureNames: [FeatureName] = []
    let isMock = false
    let modelVersion = "real-test"
    let counter = PredictionCounter()
    func predict(_ features: FeatureVector, day: TellsDay, windowCount: Int) async -> Prediction? {
        counter.increment()
        return nil
    }
}

private final class PredictionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// A store whose keyboard read waits at a gate, so a test can stop the experience during the read.
private actor GatedReader: FeatureReader {
    private let inner: InMemoryFeatureStore
    private var isClosed = true
    private var isBlocked = false
    private var waiter: CheckedContinuation<Void, Never>?

    init(_ inner: InMemoryFeatureStore) { self.inner = inner }

    func openGate() { isClosed = false; waiter?.resume(); waiter = nil }
    func waitUntilBlocked() async { while !isBlocked { try? await Task.sleep(for: .milliseconds(2)) } }

    func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] {
        let rows = try await inner.featureRows(sensor, in: interval)
        if isClosed {
            isBlocked = true
            await withCheckedContinuation { waiter = $0 }
        }
        return rows
    }
    func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { try await inner.dailyRows(days) }
    func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] { try await inner.dailySummaries(days) }
    func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { try await inner.checkIns(days) }
}

@Suite("Nudge", .serialized)
@MainActor
struct NudgeTests {
    let today = TellsDay(yyyymmdd: 20261121)

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    private func date(_ hour: Int, _ minute: Int = 0, day: Int = 21) -> Date {
        Self.utc.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private func defaults() -> (UserDefaults, () -> Void) {
        let name = "tells.nudge.test.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name) ?? .standard
        return (suite, { suite.removePersistentDomain(forName: name) })
    }

    private func coordinator(_ defaults: UserDefaults, fullScreen: Bool = false) -> NudgeCoordinator {
        NudgeCoordinator(defaults: defaults, calendar: Self.utc, isFullScreen: { fullScreen })
    }

    private func midnight(_ day: TellsDay) -> Date {
        let parts = DateComponents(year: day.yyyymmdd / 10_000, month: day.yyyymmdd / 100 % 100, day: day.yyyymmdd % 100)
        return Self.utc.date(from: parts) ?? Date(timeIntervalSince1970: 0)
    }

    private func typingRow(day: TellsDay, index: Int, keys: Double = 100) -> FeatureRow {
        let values: FeatureVector = [FeatureName("keyboard.key_count"), FeatureName("keyboard.iki_median_ms")]
            .enumerated().reduce(into: [:]) { result, item in
                if let name = item.element { result[name] = [keys, 200][item.offset] }
            }
        return FeatureRow(sensor: .keyboard, schemaVersion: 1,
                          windowStart: midnight(day).addingTimeInterval(8 * 3600 + Double(index) * 300),
                          utcOffsetMinutes: 0, day: day, coverageSeconds: 300, values: values)
    }

    private func fillDays(_ store: InMemoryFeatureStore, _ offsets: [Int], windows: Int = 12) async throws {
        for offset in offsets {
            for index in 0..<windows { try await store.save(typingRow(day: today.adding(days: offset), index: index)) }
        }
    }

    private func experience(_ coordinator: NudgeCoordinator, availability: SensorAvailability = .available,
                            onPermissions: @escaping @MainActor () -> Void = {}) -> NudgeExperience {
        NudgeExperience(coordinator: coordinator, calendar: Self.utc, keyboardAvailability: { availability },
                        openPermissions: onPermissions)
    }

    private func open(_ item: NudgeExperience, _ context: InsightContext) async -> NudgeModel? {
        _ = item.makeView(in: context)
        guard let model = item.currentModel else { return nil }
        for _ in 0..<300 where model.phase == .loading { try? await Task.sleep(for: .milliseconds(10)) }
        return model
    }

    // MARK: identity and text

    @Test func idAndOrderMatchTheSpec() {
        let (suite, clean) = defaults()
        defer { clean() }
        let item = experience(coordinator(suite))
        #expect(item.id == "nudge")
        #expect(item.menuOrder == 7)
        #expect(item.displayName == "In-the-moment nudge")
        #expect(PlaceholderExperience.all()[6].id == item.id)
        #expect(PlaceholderExperience.all()[6].displayName == item.displayName)
        #expect(PlaceholderExperience.all()[6].glyph == item.glyph)
    }

    @Test func textHasNoMedicalWordsAndNoCausesAndNoTiredClaim() {
        let period = DriftPeriod(start: date(10), end: date(11))
        let all = [NudgeText.practiceBanner, NudgeText.unreadable, NudgeText.noKeyboard, NudgeText.intro,
                   NudgeText.nudgeSwitch, NudgeText.quietHoursNote, NudgeText.timelineLabel, NudgeText.noPeriods,
                   NudgeText.learning(have: 2, need: 3), NudgeText.needsPermission(.inputMonitoring),
                   NudgeText.periodCount(1), NudgeText.periodCount(2), NudgeText.periodLine(period, calendar: Self.utc)]
            + DriftSensitivity.allCases.map(NudgeText.sensitivityName)
        let banned = ["diagnose", "disorder", "symptom", "illness", "disease", "treatment", "therapy", "health", "burnout",
                      "depression", "anxiety", "fatigue", "sleep quality", "causes", "cause ", "tired", "notification"]
        for text in all {
            for word in banned { #expect(!text.lowercased().contains(word), "\(text) has \(word)") }
        }
        #expect(NudgeText.timelineLabel == "Your typing rhythm was outside your usual range.")
    }

    @Test func countsReadWithTheRightGrammar() {
        #expect(NudgeText.periodCount(1) == "1 drift period today")
        #expect(NudgeText.periodCount(3) == "3 drift periods today")
        #expect(NudgeText.learning(have: 2, need: 3) == "Tells is learning your usual rhythm. 2 of 3 days.")
        #expect(NudgeText.learning(have: 9, need: 3) == "Tells is learning your usual rhythm. 3 of 3 days.")
        #expect(NudgeText.periodLine(DriftPeriod(start: date(9, 5), end: nil), calendar: Self.utc) == "09:05 to now")
        #expect(NudgeText.periodLine(DriftPeriod(start: date(9, 5), end: date(9, 50)), calendar: Self.utc) == "09:05 to 09:50")
    }

    // MARK: settings

    @Test func settingsStartWithTheDefaults() {
        let (suite, clean) = defaults()
        defer { clean() }
        let settings = coordinator(suite).settings
        #expect(settings.isEnabled)
        #expect(settings.sensitivity == .medium)
        #expect(settings.quietHours == nil)
    }

    @Test func settingsApplyAtOnceAndSurviveAReload() {
        let (suite, clean) = defaults()
        defer { clean() }
        let first = coordinator(suite)
        var changes = 0
        first.onSettingsChange = { changes += 1 }
        first.setEnabled(false)
        first.setSensitivity(.high)
        first.setQuietHours(QuietHours(startMinute: 1_320, endMinute: 420))
        first.setSensitivity(.high)   // no change, so no call
        #expect(changes == 3)
        let second = coordinator(suite)
        #expect(second.settings == NudgeSettings(isEnabled: false, sensitivity: .high,
                                                 quietHours: QuietHours(startMinute: 1_320, endMinute: 420)))
        second.setQuietHours(nil)
        #expect(coordinator(suite).settings.quietHours == nil)
    }

    @Test func aBadStoredValueGivesTheDefault() {
        let (suite, clean) = defaults()
        defer { clean() }
        suite.set("extreme", forKey: NudgeSettings.Key.sensitivity)
        suite.set(99_999, forKey: NudgeSettings.Key.quietStart)
        suite.set(5, forKey: NudgeSettings.Key.quietEnd)
        let settings = coordinator(suite).settings
        #expect(settings.sensitivity == .medium)
        #expect(settings.quietHours == nil)
    }

    @Test func sensitivityValuesMatchTheDesign() {
        #expect(DriftSensitivity.low.startZ == 2.5 && DriftSensitivity.low.startWindows == 4)
        #expect(DriftSensitivity.medium.startZ == 2.0 && DriftSensitivity.medium.startWindows == 3)
        #expect(DriftSensitivity.high.startZ == 1.5 && DriftSensitivity.high.startWindows == 3)
    }

    @Test func resetAllClearsSettingsPeriodsAndTheNoticeTime() {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        nudge.setEnabled(false)
        nudge.setSensitivity(.low)
        nudge.setQuietHours(QuietHours(startMinute: 60, endMinute: 120))
        nudge.setEnabled(true)
        nudge.recordDrift(isDrifting: true, now: date(10), today: today)
        #expect(nudge.claimNotice(now: date(10)))
        nudge.resetAll(defaults: suite)
        for key in NudgeSettings.Key.all { #expect(suite.object(forKey: key) == nil, "\(key)") }
        #expect(nudge.settings == NudgeSettings())
        #expect(nudge.periods(today: today).isEmpty)
        #expect(nudge.claimNotice(now: date(10, 1)))
    }

    // MARK: quiet hours

    @Test func quietHoursThatPassMidnightCoverBothSides() throws {
        let night = try #require(QuietHours(startMinute: 22 * 60, endMinute: 7 * 60))
        #expect(night.contains(minuteOfDay: 23 * 60))
        #expect(night.contains(minuteOfDay: 0))
        #expect(night.contains(minuteOfDay: 6 * 60 + 59))
        #expect(!night.contains(minuteOfDay: 7 * 60))
        #expect(!night.contains(minuteOfDay: 12 * 60))
        #expect(night.contains(minuteOfDay: 22 * 60))
        let day = try #require(QuietHours(startMinute: 9 * 60, endMinute: 17 * 60))
        #expect(day.contains(minuteOfDay: 9 * 60))
        #expect(!day.contains(minuteOfDay: 17 * 60))
        #expect(QuietHours(startMinute: 300, endMinute: 300) == nil)
        #expect(QuietHours(startMinute: -1, endMinute: 300) == nil)
        #expect(QuietHours(startMinute: 0, endMinute: 1_440) == nil)
    }

    @Test func quietHoursUseTheLocalClockNotTheTellsDay() throws {
        // 02:00 is in the Tells day of the day before (04:00 boundary), but the local clock says 02:00.
        let night = try #require(QuietHours(startMinute: 22 * 60, endMinute: 3 * 60))
        #expect(night.contains(date(2, 0), calendar: Self.utc))
        #expect(!night.contains(date(3, 30), calendar: Self.utc))
    }

    @Test func noNoticeInQuietHours() throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        nudge.setQuietHours(QuietHours(startMinute: 22 * 60, endMinute: 7 * 60))
        #expect(!nudge.claimNotice(now: date(23)))
        #expect(!nudge.claimNotice(now: date(6, 30)))
        #expect(nudge.claimNotice(now: date(12)))
    }

    // MARK: notice rules

    @Test func oneNoticeInSixtyMinutes() {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        #expect(nudge.claimNotice(now: date(10)))
        #expect(!nudge.claimNotice(now: date(10, 59)))
        #expect(nudge.claimNotice(now: date(11)))
        #expect(!nudge.claimNotice(now: date(11, 30)))
    }

    @Test func aBlockedNoticeDoesNotStartTheWait() throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        nudge.setQuietHours(QuietHours(startMinute: 10 * 60, endMinute: 10 * 60 + 30))
        #expect(!nudge.claimNotice(now: date(10, 10)))
        #expect(nudge.claimNotice(now: date(10, 40)))
    }

    @Test func noNoticeWhenTheNudgeIsOffOrAFullScreenAppIsActive() {
        let (suite, clean) = defaults()
        defer { clean() }
        let off = coordinator(suite)
        off.setEnabled(false)
        #expect(!off.claimNotice(now: date(10)))
        off.setEnabled(true)
        #expect(off.claimNotice(now: date(10)))
        let (other, cleanOther) = defaults()
        defer { cleanOther() }
        let full = coordinator(other, fullScreen: true)
        #expect(!full.claimNotice(now: date(10)))
    }

    // MARK: drift periods

    @Test func aPeriodKeepsOnlyStartAndEndTimes() {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        #expect(nudge.recordDrift(isDrifting: false, now: date(9), today: today) == false)
        #expect(nudge.recordDrift(isDrifting: true, now: date(10), today: today))
        #expect(nudge.recordDrift(isDrifting: true, now: date(10, 5), today: today) == false)
        #expect(nudge.periods(today: today) == [DriftPeriod(start: date(10), end: nil)])
        #expect(nudge.recordDrift(isDrifting: false, now: date(10, 45), today: today) == false)
        #expect(nudge.recordDrift(isDrifting: true, now: date(14), today: today))
        #expect(nudge.periods(today: today) == [DriftPeriod(start: date(10), end: date(10, 45)),
                                                DriftPeriod(start: date(14), end: nil)])
    }

    @Test func periodsClearWhenTheTellsDayChanges() {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        nudge.recordDrift(isDrifting: true, now: date(23), today: today)
        nudge.recordDrift(isDrifting: false, now: date(23, 30), today: today)
        let tomorrow = today.adding(days: 1)
        #expect(nudge.periods(today: tomorrow).isEmpty)
        // 00:30 is still the Tells day of the day before (DEC-3), so the periods stay until 04:00.
        #expect(nudge.periods(today: today).count == 1)
        nudge.recordDrift(isDrifting: false, now: date(4, 5, day: 22), today: tomorrow)
        #expect(nudge.periods(today: tomorrow).isEmpty)
        #expect(nudge.periods(today: today).isEmpty)
    }

    @Test func aDriftThatGoesOnAcrossTheDayChangeStartsANewPeriod() {
        let (suite, clean) = defaults()
        defer { clean() }
        let nudge = coordinator(suite)
        nudge.recordDrift(isDrifting: true, now: date(3, 50, day: 22), today: today)
        let tomorrow = today.adding(days: 1)
        #expect(nudge.recordDrift(isDrifting: true, now: date(4, 5, day: 22), today: tomorrow) == false)
        #expect(nudge.periods(today: tomorrow) == [DriftPeriod(start: date(4, 5, day: 22), end: nil)])
    }

    @Test func timelineUsesThe0400Boundary() {
        #expect(NudgeTimeline.fraction(of: date(4), calendar: Self.utc) == 0)
        #expect(NudgeTimeline.fraction(of: date(16), calendar: Self.utc) == 0.5)
        #expect(NudgeTimeline.fraction(of: date(3, 59), calendar: Self.utc) > 0.99)
        let open = DriftPeriod(start: date(10), end: nil)
        let span = NudgeTimeline.span(open, now: date(12), calendar: Self.utc)
        #expect(span.to > span.from)
    }

    // MARK: states

    @Test func readyStateWithRealDataAndARealModel() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let store = InMemoryFeatureStore()
        try await fillDays(store, [-1, -2, -3])
        let real = RealModel()
        let context = InsightContext(store: store, model: real, today: today)
        let item = experience(coordinator(suite))
        #expect(await item.state(in: context) == .ready)
        let model = try #require(await open(item, context))
        #expect(model.phase == .loaded(usableDays: 3))
        #expect(!model.isPractice)
        #expect(real.counter.count == 0)   // no prediction, so no check-in gate is needed
        item.stop()
    }

    @Test func practiceStateWithTheMockModel() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let store = InMemoryFeatureStore()
        try await fillDays(store, [-1, -2, -3])
        let context = InsightContext(store: store, model: MockModelProvider(), today: today)
        let item = experience(coordinator(suite))
        #expect(await item.state(in: context) == .practice)
        let model = try #require(await open(item, context))
        #expect(model.isPractice)
        item.stop()
    }

    @Test func notEnoughDataUntilThreeUsableDays() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let store = InMemoryFeatureStore()
        try await fillDays(store, [-1, -2])
        try await fillDays(store, [-3], windows: 11)    // 11 typing windows is not a usable day
        try await fillDays(store, [0])                   // today does not count
        let context = InsightContext(store: store, model: MockModelProvider(), today: today)
        let item = experience(coordinator(suite))
        #expect(await item.state(in: context) == .notEnoughData(have: 2, need: 3, unit: "days"))
        let model = try #require(await open(item, context))
        #expect(model.phase == .loaded(usableDays: 2))
        item.stop()
    }

    @Test func notEnoughDataWithNoRowsAndRowsWithTooFewKeys() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let store = InMemoryFeatureStore()
        let context = InsightContext(store: store, model: RealModel(), today: today)
        let item = experience(coordinator(suite))
        #expect(await item.state(in: context) == .notEnoughData(have: 0, need: 3, unit: "days"))
        for offset in [-1, -2, -3] {
            for index in 0..<12 { try await store.save(typingRow(day: today.adding(days: offset), index: index, keys: 19)) }
        }
        #expect(await item.state(in: context) == .notEnoughData(have: 0, need: 3, unit: "days"))
    }

    @Test func permissionDeniedState() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        var opened = 0
        let context = InsightContext(store: InMemoryFeatureStore(), model: RealModel(), today: today)
        for availability in [SensorAvailability.permissionDenied(.inputMonitoring), .permissionNotAsked(.inputMonitoring)] {
            let item = experience(coordinator(suite), availability: availability) { opened += 1 }
            #expect(await item.state(in: context) == .permissionDenied(.inputMonitoring))
            let model = try #require(await open(item, context))
            #expect(model.phase == .permission(.inputMonitoring))
            model.openPermissions()
            item.stop()
        }
        #expect(opened == 2)
        #expect(NudgeText.needsPermission(.inputMonitoring) == "Tells needs Input Monitoring for this.")
    }

    @Test func notOnThisMacState() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let context = InsightContext(store: InMemoryFeatureStore(), model: RealModel(), today: today)
        let item = experience(coordinator(suite), availability: .notOnThisMac)
        #expect(await item.state(in: context) == .notOnThisMac(hardware: "keyboard"))
        let model = try #require(await open(item, context))
        #expect(model.phase == .notOnThisMac)
        item.stop()
    }

    @Test func anUnreadableStoreShowsItsOwnState() async throws {
        struct Broken: FeatureReader {
            struct Failure: Error {}
            func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] { throw Failure() }
            func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { throw Failure() }
            func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] { throw Failure() }
            func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { throw Failure() }
        }
        let (suite, clean) = defaults()
        defer { clean() }
        let context = InsightContext(store: Broken(), model: RealModel(), today: today) { _ in }
        let item = experience(coordinator(suite))
        let model = try #require(await open(item, context))
        #expect(model.phase == .unreadable)
        item.stop()
    }

    // MARK: view settings

    @Test func theViewChangesTheSharedSettingsAndTheTimelineFollows() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let store = InMemoryFeatureStore()
        try await fillDays(store, [-1, -2, -3])
        let nudge = coordinator(suite)
        let item = experience(nudge)
        let model = try #require(await open(item, InsightContext(store: store, model: RealModel(), today: today)))
        model.setEnabled(false)
        model.setSensitivity(.low)
        model.setQuietHours(QuietHours.suggested)
        #expect(nudge.settings == NudgeSettings(isEnabled: false, sensitivity: .low, quietHours: QuietHours.suggested))
        #expect(model.periods.isEmpty)
        nudge.recordDrift(isDrifting: true, now: date(10), today: today)
        #expect(model.periods.count == 1)
        item.stop()
    }

    // MARK: stop

    @Test func stopEndsTaskWorkAndLateCallsChangeNothing() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let store = InMemoryFeatureStore()
        try await fillDays(store, [-1, -2, -3])
        let nudge = coordinator(suite)
        let item = experience(nudge)
        let model = try #require(await open(item, InsightContext(store: store, model: RealModel(), today: today)))
        item.stop()
        item.stop()
        #expect(model.currentLoadTask == nil)
        #expect(item.currentModel == nil)
        model.setEnabled(false)
        model.setSensitivity(.high)
        model.setQuietHours(QuietHours.suggested)
        model.start()
        #expect(model.currentLoadTask == nil)
        #expect(nudge.settings == NudgeSettings())
    }

    @Test func stopDuringLoadCancelsTheTaskAndIgnoresTheLateResult() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let inner = InMemoryFeatureStore()
        try await fillDays(inner, [-1, -2, -3])
        let gated = GatedReader(inner)
        let item = experience(coordinator(suite))
        _ = item.makeView(in: InsightContext(store: gated, model: RealModel(), today: today) { _ in })
        let model = try #require(item.currentModel)
        let pending = try #require(model.currentLoadTask)
        await gated.waitUntilBlocked()
        item.stop()
        #expect(pending.isCancelled)
        #expect(model.currentLoadTask == nil)
        await gated.openGate()
        await pending.value
        #expect(model.phase == .loading)
    }

    @Test func aNewViewStopsTheOldModel() async throws {
        let (suite, clean) = defaults()
        defer { clean() }
        let context = InsightContext(store: InMemoryFeatureStore(), model: RealModel(), today: today)
        let item = experience(coordinator(suite))
        _ = item.makeView(in: context)
        let first = try #require(item.currentModel)
        _ = item.makeView(in: context)
        #expect(item.currentModel !== first)
        #expect(first.currentLoadTask == nil)
        item.stop()
    }
}
