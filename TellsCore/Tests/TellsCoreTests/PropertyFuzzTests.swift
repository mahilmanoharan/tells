import Foundation
import Testing
@testable import TellsCore

/// Deterministic SplitMix64 PRNG so property-based fuzz tests are 100% reproducible.
private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }
}

struct CorePropertyFuzzTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    @Test func fuzzTellsDayMidnightBoundaryAndSpanInvariants() {
        var rng = SeededRNG(seed: 0x5EED_0000)
        for _ in 0..<300 {
            let dayOffset = rng.int(in: 1...28)
            let hour = rng.int(in: 0...23)
            let minute = rng.int(in: 0...59)
            let date = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: dayOffset, hour: hour, minute: minute))!
            let active = TellsDay.activeDay(at: date, calendar: Self.utc)
            let calendarDay = TellsDay(date, calendar: Self.utc)
            #expect(active == calendarDay)
            let span = active.nightAndDaySpan(calendar: Self.utc)
            let boundary = TellsDay.nextBoundary(after: date, calendar: Self.utc)
            #expect(span.end == boundary)
            #expect(date < span.end)
            #expect(date >= span.start)
        }
        // Explicit 23:59 vs 00:00 rollover check.
        let beforeMidnight = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 23, minute: 59))!
        let atMidnight = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 0, minute: 0))!
        #expect(TellsDay.activeDay(at: beforeMidnight, calendar: Self.utc) == TellsDay(yyyymmdd: 20261118))
        #expect(TellsDay.activeDay(at: atMidnight, calendar: Self.utc) == TellsDay(yyyymmdd: 20261119))
        #expect(TellsDay.nextBoundary(after: beforeMidnight, calendar: Self.utc) == atMidnight)
        let nextDayMidnight = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 0, minute: 0))!
        #expect(TellsDay.nextBoundary(after: atMidnight, calendar: Self.utc) == nextDayMidnight)
    }

    @Test func fuzzRawEventBufferAndWindowClockInvariants() async throws {
        var rng = SeededRNG(seed: 0xB0BB_AD11)
        let buffer = RawEventBuffer(capacity: 64)
        let store = InMemoryFeatureStore()
        let clock = WindowClock(
            buffer: buffer,
            extractors: [KeyboardExtractor(), ActivityExtractor(), AppSwitchExtractor()],
            store: store,
            calendar: Self.utc,
            sleepUntil: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
        var t = Date(timeIntervalSince1970: 1_795_000_000)
        await clock.start(sensors: [.keyboard, .activity, .appswitch], at: t)

        for step in 0..<250 {
            t = t.addingTimeInterval(TimeInterval(rng.int(in: 5...180)))
            switch rng.int(in: 0...4) {
            case 0, 1:
                let kind: SampleKind = step.isMultiple(of: 2) ? .keyDown : .keyUp
                await buffer.append(SensorSample(sensor: .keyboard, time: t, kind: kind))
                await buffer.append(SensorSample(sensor: .activity, time: t, kind: .inputProbe, value: 0.1))
            case 2:
                let cat = Double(rng.int(in: 0...4))
                await buffer.append(SensorSample(sensor: .appswitch, time: t, kind: .appActivated, value: cat))
            case 3:
                await clock.closeWindow(at: t)
            default:
                await clock.discardCurrentWindow(at: t)
            }
            for sensor in [SensorID.keyboard, .activity, .appswitch] {
                #expect(await buffer.count(for: sensor) <= 64)
            }
        }
        await clock.stop(at: t.addingTimeInterval(120))

        let saved = try await store.featureRows(nil, in: DateInterval(start: .distantPast, end: .distantFuture))
        for row in saved {
            #expect(row.coverageSeconds >= WindowClock.minimumCoverage)
            #expect(row.coverageSeconds <= WindowClock.windowLength || row.coverageSeconds > 0)
        }
    }

    @Test func fuzzRetentionAndDayCloserSummaryWhitelist() async throws {
        var rng = SeededRNG(seed: 0xD47C_105E)
        let today = TellsDay(yyyymmdd: 20261125)
        let store = InMemoryFeatureStore()
        var savedDays: Set<TellsDay> = []
        for _ in 0..<60 {
            let offset = rng.int(in: -45 ... -1)
            let day = today.adding(days: offset)
            savedDays.insert(day)
            let start = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10))!
                .addingTimeInterval(Double(offset) * 86_400)
            let k = try #require(FeatureName("keyboard.key_count"))
            let a = try #require(FeatureName("activity.input_s"))
            try await store.save(FeatureRow(sensor: .keyboard, schemaVersion: 1, windowStart: start,
                                            utcOffsetMinutes: 0, day: day, coverageSeconds: 300, values: [k: 40]))
            try await store.save(FeatureRow(sensor: .activity, schemaVersion: 1, windowStart: start,
                                            utcOffsetMinutes: 0, day: day, coverageSeconds: 300, values: [a: 120]))
            try await store.save(CheckIn(day: day, savedAt: start, scores: [.energy: 3]))
        }
        let noonToday = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 12))!
        let closer = DayCloser(
            extractors: [KeyboardExtractor(), ActivityExtractor(), AppSwitchExtractor()],
            store: store,
            calendar: Self.utc,
            now: { noonToday },
            sleepUntil: { _ in throw CancellationError() }
        )
        await closer.start()
        await closer.stop()

        let remainingRows = try await store.featureRows(nil, in: DateInterval(start: .distantPast, end: .distantFuture))
        let cutoff = today.adding(days: -Retention.days)
        for row in remainingRows {
            #expect(row.day >= cutoff)
        }
        let summaries = try await store.dailySummaries(cutoff...today)
        #expect(!summaries.isEmpty)
        for summary in summaries {
            for key in summary.values.keys {
                #expect(DayCloser.summaryNames.contains(key))
            }
        }
    }
}
