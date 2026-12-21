import Foundation
import Synchronization
import Testing
@testable import TellsCore

struct DayCloserTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()
    private let day = TellsDay(yyyymmdd: 20261118)

    private func date(_ d: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Self.utc.date(from: DateComponents(year: 2026, month: 11, day: d, hour: hour, minute: minute)) ?? .distantPast
    }

    private func dayRow(_ sensor: SensorID, _ values: [String: Double], at start: Date, day rowDay: TellsDay? = nil) throws -> FeatureRow {
        FeatureRow(sensor: sensor, schemaVersion: 1, windowStart: start, utcOffsetMinutes: 0, day: rowDay ?? day,
                   coverageSeconds: 300,
                   values: Dictionary(uniqueKeysWithValues: try values.map { (try name($0.key), $0.value) }))
    }

    private func fill(_ store: InMemoryFeatureStore) async throws {
        try await store.save(dayRow(.keyboard, ["keyboard.key_count": 30], at: date(18, 9)))
        try await store.save(dayRow(.keyboard, ["keyboard.key_count": 20], at: date(18, 9, 5)))
        try await store.save(dayRow(.activity, ["activity.input_s": 120, "activity.leading_idle_s": 60,
                                                "activity.trailing_idle_s": 60], at: date(18, 10)))
        try await store.save(dayRow(.appswitch, ["appswitch.switch_count": 5], at: date(18, 10)))
    }

    private func closer(_ store: InMemoryFeatureStore, now: Date,
                        sleepUntil: @escaping @Sendable (Date) async throws -> Void = { _ in throw CancellationError() }) -> DayCloser {
        DayCloser(extractors: [KeyboardExtractor(), ActivityExtractor(), AppSwitchExtractor()], store: store,
                  calendar: Self.utc, now: { now }, sleepUntil: sleepUntil)
    }

    @Test func closesTheDayWithOneDailyRowAndOneSummary() async throws {
        let store = InMemoryFeatureStore()
        try await fill(store)
        await closer(store, now: date(19, 0)).close(day: day)

        let dailyRows = try await store.dailyRows(day...day)
        let summaries = try await store.dailySummaries(day...day)
        #expect(dailyRows.count == 1)
        #expect(summaries.count == 1)
        let daily = try #require(dailyRows.first)
        #expect(daily.schemaVersions == [.keyboard: 1, .activity: 1, .appswitch: 1])
        #expect(daily.values[try name("keyboard.day_key_count")] == 50)
        #expect(daily.values[try name("appswitch.day_switch_count")] == 5)
        #expect(daily.values[try name("activity.input_min")] == 2)
    }

    @Test func summaryHasOnlyTheSixNamesAndAbsentNamesStayAbsent() async throws {
        let store = InMemoryFeatureStore()
        try await fill(store)
        await closer(store, now: date(19, 0)).close(day: day)

        let summary = try #require(try await store.dailySummaries(day...day).first)
        let expected: [String: Double] = ["keyboard.day_key_count": 50, "activity.input_min": 2,
                                          "activity.first_input_min": 601, "activity.last_input_min": 604,
                                          "appswitch.day_switch_count": 5]
        #expect(Dictionary(uniqueKeysWithValues: summary.values.map { ($0.key.rawValue, $0.value) }) == expected)
        // keyboard.day_iki_median_ms is one of the 6 names. 2 typing windows are too few, so it is absent.
        #expect(summary.values[try name("keyboard.day_iki_median_ms")] == nil)
        #expect(Set(DayCloser.summaryNames.map(\.rawValue)).count == 6)
    }

    @Test func closeDeletesExpiredRowsButKeepsSummaries() async throws {
        let store = InMemoryFeatureStore()
        let old = day.adding(days: -40)
        try await store.save(row(.keyboard, minute: 0, day: old))
        try await store.save(DailySummary(day: old, values: [:]))
        await closer(store, now: date(19, 0)).close(day: day)

        #expect(try await store.featureRows(nil, in: DateInterval(start: .distantPast, end: .distantFuture)).isEmpty)
        #expect(try await store.dailySummaries(old...old).count == 1)
    }

    @Test func startDeletesExpiredDataOnceAndLoopClosesAtMidnightOnTheNextDay() async throws {
        let store = InMemoryFeatureStore()
        try await fill(store)
        let old = day.adding(days: -40)
        try await store.save(DailyRow(day: old, schemaVersions: [:], values: [:]))
        let waits = Mutex<[Date]>([])
        let target = closer(store, now: date(18, 20)) { until in
            let count = waits.withLock { $0.append(until); return $0.count }
            if count > 1 { throw CancellationError() }
        }

        await target.start()
        #expect(try await store.dailyRows(old...old).isEmpty)          // deleted at start, before any close
        await target.waitForLoop()

        #expect(waits.withLock { $0 }.first == date(19, 0))
        #expect(try await store.dailyRows(day...day).count == 1)
        #expect(try await store.dailySummaries(day...day).count == 1)
    }

    @Test func spanRunsFrom1800OnTheDayBeforeTo0000OnTheDayAfter() {
        let span = DayCloser.span(of: day, calendar: Self.utc)
        #expect(span.start == date(17, 18))
        #expect(span.end == date(19, 0))
    }

    @Test func startAt2359UsesMidnightAlignedDayForExpireAndDoesNotCloseCurrentDayEarly() async throws {
        let store = InMemoryFeatureStore()
        // At 23:59 on Nov 18, current DEC-19 day is still Nov 18 (day).
        // Day `day.adding(days: -30)` is NOT expired when today == Nov 18,
        // whereas it WOULD be expired if today were mistakenly Nov 19.
        let boundaryKeep = day.adding(days: -30)
        try await store.save(DailyRow(day: boundaryKeep, schemaVersions: [:], values: [:]))
        try await fill(store) // rows for Nov 18

        let target = closer(store, now: date(18, 23, 59))
        await target.start()
        await target.stop()

        #expect(try await store.dailyRows(boundaryKeep...boundaryKeep).count == 1)
        #expect(try await store.dailyRows(day...day).isEmpty)
    }

    @Test func startAt0000RollsOverToNewDayAndClosesYesterday() async throws {
        let store = InMemoryFeatureStore()
        // At 00:00 on Nov 19, current DEC-19 day is Nov 19, so `day.adding(days: -30)` expires and Nov 18 closes.
        let boundaryExpire = day.adding(days: -30)
        try await store.save(DailyRow(day: boundaryExpire, schemaVersions: [:], values: [:]))
        try await fill(store) // rows for Nov 18

        let target = closer(store, now: date(19, 0))
        await target.start()
        await target.stop()

        #expect(try await store.dailyRows(boundaryExpire...boundaryExpire).isEmpty)
        #expect(try await store.dailyRows(day...day).count == 1)
    }

    @Test func closeExcludesRowAt0000OnNextDayBoundary() async throws {
        let store = InMemoryFeatureStore()
        try await fill(store)
        // Row at 00:00 on Nov 19 sits exactly on span.end and must not be folded into Nov 18.
        try await store.save(dayRow(.keyboard, ["keyboard.key_count": 999], at: date(19, 0), day: day))

        await closer(store, now: date(19, 0)).close(day: day)

        let daily = try #require(try await store.dailyRows(day...day).first)
        #expect(daily.values[try name("keyboard.day_key_count")] == 50)
    }

    @Test func startAt0900CatchesUpMissedYesterday() async throws {
        let store = InMemoryFeatureStore()
        try await fill(store) // rows for Nov 18

        let target = closer(store, now: date(19, 9))
        await target.start()
        await target.stop()

        let daily = try #require(try await store.dailyRows(day...day).first)
        #expect(daily.values[try name("keyboard.day_key_count")] == 50)
        #expect(try await store.dailySummaries(day...day).count == 1)
    }

    @Test func startCrossing0000DuringInitDoesNotSkipClosingYesterday() async throws {
        final class ShiftingClock: @unchecked Sendable {
            private let lock = NSLock()
            private var times: [Date]
            init(_ times: [Date]) { self.times = times }
            func next() -> Date {
                lock.lock(); defer { lock.unlock() }
                if times.count > 1 { return times.removeFirst() }
                return times[0]
            }
        }
        let store = InMemoryFeatureStore()
        let prevDay = day.adding(days: -1)
        try await store.save(dayRow(.keyboard, ["keyboard.key_count": 42], at: date(17, 10), day: prevDay))
        let clock = ShiftingClock([date(18, 23, 59), date(19, 0, 1)])
        let waits = Mutex<[Date]>([])
        let target = DayCloser(
            extractors: [KeyboardExtractor(), ActivityExtractor(), AppSwitchExtractor()],
            store: store,
            calendar: Self.utc,
            now: { clock.next() },
            sleepUntil: { until in
                let count = waits.withLock { $0.append(until); return $0.count }
                if count > 1 { throw CancellationError() }
            }
        )

        await target.start()
        await target.waitForLoop()

        #expect(waits.withLock { $0 }.first == date(19, 0))
        let daily = try #require(try await store.dailyRows(prevDay...prevDay).first)
        #expect(daily.values[try name("keyboard.day_key_count")] == 42)
    }

    @Test func stopDuringCatchUpPreventsFurtherDailyRowSaves() async throws {
        actor GatedStore: FeatureStore {
            let inner: InMemoryFeatureStore
            private var blocked = false
            private var entered = false
            private var waiter: CheckedContinuation<Void, Never>?
            init(_ inner: InMemoryFeatureStore) { self.inner = inner }
            func waitUntilBlocked() async { while !entered { try? await Task.sleep(for: .milliseconds(2)) } }
            func release() { waiter?.resume(); waiter = nil }
            func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] {
                let rows = try await inner.featureRows(sensor, in: interval)
                // Block the per-day closeDay read (catchUp passes the multi-day span first, then closeDay reads 1 day span).
                if !blocked, interval.duration <= 35 * 3600 {
                    blocked = true
                    entered = true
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

        let inner = InMemoryFeatureStore()
        try await fill(inner)
        let gated = GatedStore(inner)
        let target = DayCloser(
            extractors: [KeyboardExtractor(), ActivityExtractor(), AppSwitchExtractor()],
            store: gated,
            calendar: Self.utc,
            now: { date(19, 9) },
            sleepUntil: { _ in throw CancellationError() }
        )

        let startTask = Task { await target.start() }
        await gated.waitUntilBlocked()
        let stopTask = Task { await target.stop() }
        await gated.release()
        await startTask.value
        await stopTask.value

        #expect(try await inner.dailyRows(day...day).isEmpty)
    }
}

extension DayCloserTests {
    @Test func midnightWaitsForTheLastWindowEvenWhenTheDailyTimerFiresFirst() async throws {
        let store = InMemoryFeatureStore()
        let midnight = date(19, 0)
        try await fill(store)
        let buffer = RawEventBuffer()
        let clock = WindowClock(buffer: buffer, extractors: [KeyboardExtractor()], store: store,
                                calendar: Self.utc, sleepUntil: { _ in throw CancellationError() })
        await clock.start(sensors: [.keyboard], at: date(18, 23, 55))
        for i in 0..<10 {
            await buffer.append(SensorSample(sensor: .keyboard, time: date(18, 23, 56).addingTimeInterval(Double(i)), kind: .keyDown))
        }
        let daily = DayCloser(extractors: [KeyboardExtractor()], store: store, clock: clock, calendar: Self.utc)
        await daily.close(day: day)
        await clock.closeWindow(at: midnight)
        await clock.stop(at: midnight)
        let key = try name("keyboard.day_key_count")
        #expect(try await store.dailyRows(day...day).first?.values[key] == 60)
        #expect(try await store.dailySummaries(day...day).first?.values[key] == 60)
        #expect(try await store.featureRows(.keyboard, in: DateInterval(start: date(18, 0), end: midnight)).count == 3)
    }
}
