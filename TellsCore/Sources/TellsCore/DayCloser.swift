import Foundation

/// Closes a day at 00:00 midnight local on the next day (DEC-19). It runs each extractor on the rows of the day,
/// saves one `DailyRow` and one `DailySummary`, and then deletes expired data (SPEC.md 4.3).
/// It has no timer of its own: the injected `sleepUntil` waits, as in `WindowClock`.
public actor DayCloser {
    /// The only names that a `DailySummary` keeps (SPEC.md 3.5, DEC-6).
    public static let summaryNames: [FeatureName] = [
        "keyboard.day_key_count", "keyboard.day_iki_median_ms",
        "activity.input_min", "activity.first_input_min", "activity.last_input_min",
        "appswitch.day_switch_count",
    ].compactMap { FeatureName($0) }

    private let extractors: [any FeatureExtractor]
    private let store: any FeatureStore
    private let clock: WindowClock?
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let sleepUntil: @Sendable (Date) async throws -> Void
    private let onFailure: @Sendable (any Error) -> Void
    private var loop: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var startGeneration = 0

    public init(extractors: [any FeatureExtractor], store: any FeatureStore, clock: WindowClock? = nil, calendar: Calendar = .current,
                now: @escaping @Sendable () -> Date = { Date() },
                sleepUntil: @escaping @Sendable (Date) async throws -> Void = { date in
                    try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
                },
                onFailure: @escaping @Sendable (any Error) -> Void = { _ in }) {
        self.extractors = extractors
        self.store = store
        self.clock = clock
        self.calendar = calendar
        self.now = now
        self.sleepUntil = sleepUntil
        self.onFailure = onFailure
    }

    /// Deletes expired data once, catches up unclosed recent days, then closes each day at its 00:00 boundary until `stop()`.
    public func start() async {
        startGeneration += 1
        let mine = startGeneration
        let oldStart = startTask
        let oldLoop = loop
        startTask = nil
        loop = nil
        oldStart?.cancel()
        oldLoop?.cancel()
        await oldStart?.value
        await oldLoop?.value
        guard mine == startGeneration, !Task.isCancelled else { return }

        let startTime = now()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.prepareAndRun(startTime: startTime, generation: mine)
        }
        startTask = task
        await task.value
    }

    private func prepareAndRun(startTime: Date, generation mine: Int) async {
        let currentDay = nextClose(after: startTime).day
        await expire(today: currentDay)
        guard mine == startGeneration, !Task.isCancelled else { return }

        await catchUp(before: currentDay, generation: mine)
        guard mine == startGeneration, !Task.isCancelled else { return }

        loop = Task { [weak self] in await self?.runLoop(after: startTime) }
    }

    public func stop() async {
        startGeneration += 1
        let oldStart = startTask
        let oldLoop = loop
        startTask = nil
        loop = nil
        oldStart?.cancel()
        oldLoop?.cancel()
        await oldStart?.value
        await oldLoop?.value
    }

    func waitForLoop() async { await loop?.value }

    /// The day that closes next: the day before the one that holds the 00:00 boundary after `time`.
    func nextClose(after time: Date) -> (day: TellsDay, at: Date) {
        // DEFAULT: D-072
        let boundary = TellsDay.nextBoundary(after: time, calendar: calendar)
        return (TellsDay(boundary, calendar: calendar).adding(days: -1), boundary)
    }

    /// Makes the day rows of `day`, saves them and deletes expired data.
    func close(day: TellsDay) async {
        // Both timers can wake at midnight. Finish all pending periods before reading the day.
        await clock?.closeWindow(at: Self.span(of: day, calendar: calendar).end)
        await closeDay(day, generation: nil)
        await expire(today: day.adding(days: 1))
    }

    private func closeDay(_ day: TellsDay, generation: Int?) async {
        let span = Self.span(of: day, calendar: calendar)
        do {
            let rows = try await store.featureRows(nil, in: span).filter { $0.windowStart < span.end }
            if let generation, (generation != startGeneration || Task.isCancelled) { return }
            var values = FeatureVector()
            var versions: [SensorID: Int] = [:]
            for extractor in extractors {
                // Each extractor takes the rows it needs. `AppSwitchExtractor` also reads `activity` rows (D-066).
                values.merge(extractor.extractDay(rows, day: day)) { first, _ in first }
                if rows.contains(where: { $0.sensor == extractor.sensor }) { versions[extractor.sensor] = extractor.schemaVersion }
            }
            if let generation, (generation != startGeneration || Task.isCancelled) { return }
            let daily = DailyRow(day: day, schemaVersions: versions, values: values)
            let summary = DailySummary(day: day, values: values.filter { Self.summaryNames.contains($0.key) })
            try await retryWrite { try await store.saveDay(daily, summary: summary) }
        } catch {
            onFailure(error)
        }
    }

    private func catchUp(before currentDay: TellsDay, generation mine: Int) async {
        let first = currentDay.adding(days: -Retention.days)
        let last = currentDay.adding(days: -1)
        guard first <= last else { return }
        let range = first...last
        do {
            let existing = try await store.dailyRows(range)
            guard mine == startGeneration, !Task.isCancelled else { return }
            let closedDays = Set(existing.map(\.day))
            let span = DateInterval(
                start: Self.span(of: first, calendar: calendar).start,
                end: Self.span(of: last, calendar: calendar).end
            )
            let rows = try await store.featureRows(nil, in: span)
            guard mine == startGeneration, !Task.isCancelled else { return }
            let daysWithRows = Set(rows.map(\.day))
            for offset in 0..<Retention.days {
                let day = first.adding(days: offset)
                guard day <= last, !closedDays.contains(day), daysWithRows.contains(day) else { continue }
                guard mine == startGeneration, !Task.isCancelled else { return }
                await closeDay(day, generation: mine)
            }
        } catch {
            onFailure(error)
        }
    }

    /// DEC-19: from 18:00 on day-1 to 00:00 on day+1, local time.
    static func span(of day: TellsDay, calendar: Calendar) -> DateInterval {
        day.nightAndDaySpan(calendar: calendar)
    }

    private func runLoop(after initialTime: Date) async {
        var after = initialTime
        while !Task.isCancelled {
            let next = nextClose(after: after)
            after = next.at
            do { try await sleepUntil(next.at) } catch { return }
            if Task.isCancelled { return }
            await close(day: next.day)
        }
    }

    private func expire(today: TellsDay? = nil) async {
        let cutoff = today ?? TellsDay(now(), calendar: calendar)
        do { try await retryWrite { try await store.deleteExpired(today: cutoff) } } catch { onFailure(error) }
    }
}
