import Foundation

/// Closes each 5-minute window and turns its raw samples into one `FeatureRow` for each sensor
/// (SPEC.md 1.2 steps 3 to 6). It has no timer of its own: the injected `sleepUntil` waits.
public actor WindowClock {
    public static let windowLength: TimeInterval = 300

    // DEFAULT: D-036
    public static let minimumCoverage: TimeInterval = 60

    private let buffer: RawEventBuffer
    private let extractors: [SensorID: any FeatureExtractor]
    private let store: any FeatureStore
    private let calendar: Calendar
    private let sleepUntil: @Sendable (Date) async throws -> Void
    private let onSaveFailure: @Sendable (any Error) -> Void
    private let onWindowClosed: @Sendable (Date) -> Void

    private var running: Set<SensorID> = []
    private var windowStart: Date?
    private var sensorStart: [SensorID: Date] = [:]   // late sensors, until the window closes
    private var lastAppCategory: Double?      // in memory only; stop clears it (D-066)
    private var loop: Task<Void, Never>?
    private var loopGeneration = 0
    private var acceptingAdd = false
    private var lifecycleGate = ActorSerialGate()
    private var closeGate = ActorSerialGate()

    public init(buffer: RawEventBuffer, extractors: [any FeatureExtractor], store: any FeatureStore,
                calendar: Calendar = .current,
                sleepUntil: @escaping @Sendable (Date) async throws -> Void = { date in
                    try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
                },
                onSaveFailure: @escaping @Sendable (any Error) -> Void = { _ in },
                onWindowClosed: @escaping @Sendable (Date) -> Void = { _ in }) {
        self.buffer = buffer
        self.extractors = Dictionary(extractors.map { ($0.sensor, $0) }, uniquingKeysWith: { first, _ in first })
        self.store = store
        self.calendar = calendar
        self.sleepUntil = sleepUntil
        self.onSaveFailure = onSaveFailure
        self.onWindowClosed = onWindowClosed
    }

    /// Opens a window at `time` for the sensors that run. It ends at the next 5-minute boundary.
    // DEFAULT: D-067
    public func start(sensors: Set<SensorID>, at time: Date) async {
        await acquireLifecycleLock()
        defer { releaseLifecycleLock() }
        acceptingAdd = false
        await endLoop()
        await acquireCloseLock()
        do {
            running = sensors
            sensorStart = [:]
            windowStart = time
            lastAppCategory = nil
            acceptingAdd = true
        }
        releaseCloseLock()
        guard !sensors.isEmpty else { return }
        loopGeneration += 1
        let generation = loopGeneration
        loop = Task { [weak self] in await self?.runLoop(generation: generation) }
    }

    /// Adds sensors that started at `time`, after the window opened. Their row in this window covers
    /// only the time from `time` to the close, and is skipped under 60 s.
    // DEFAULT: D-080
    public func add(sensors: Set<SensorID>, at time: Date) {
        guard acceptingAdd, windowStart != nil, !sensors.isEmpty else { return }
        running.formUnion(sensors)
        for sensor in sensors { sensorStart[sensor] = time }
        if loop == nil {
            loopGeneration += 1
            let generation = loopGeneration
            loop = Task { [weak self] in await self?.runLoop(generation: generation) }
        }
    }

    /// Closes the current window as a partial window. It clears the buffer and the last app category.
    public func stop(at time: Date) async {
        await acquireLifecycleLock()
        defer { releaseLifecycleLock() }
        acceptingAdd = false
        await endLoop()
        await acquireCloseLock()
        defer { releaseCloseLock() }
        await finishPeriods(through: time, stopping: true)
        running = []
        sensorStart = [:]
        windowStart = nil
        lastAppCategory = nil
        await buffer.removeAll()
    }

    /// Discards the active window's buffered samples and state without saving rows.
    /// Waits for any in-flight window close to complete, then resets `windowStart` to `time` if running.
    public func discardCurrentWindow(at time: Date) async {
        await acquireLifecycleLock()
        defer { releaseLifecycleLock() }
        await acquireCloseLock()
        defer { releaseCloseLock() }
        await buffer.removeAll()
        lastAppCategory = nil
        sensorStart = [:]
        if windowStart != nil {
            windowStart = time
        }
    }

    /// Closes the window at `boundary` and opens the next one. The loop calls it. Tests call it too.
    func closeWindow(at boundary: Date, generation: Int? = nil) async {
        await acquireCloseLock()
        defer { releaseCloseLock() }
        if let generation, (Task.isCancelled || generation != loopGeneration) { return }
        await finishPeriods(through: boundary, stopping: false)
    }

    /// The caller holds the close lock. A delayed timer can cross more than one boundary.
    private func finishPeriods(through boundary: Date, stopping: Bool) async {
        while let start = windowStart, start < boundary, !running.isEmpty {
            let end = min(nextBoundary(after: start), boundary)
            let final = stopping && end == boundary
            await close(window: DateInterval(start: start, end: end), carryOver: !final, nextWindowStart: final ? nil : end)
        }
    }

    public var isRunning: Bool { windowStart != nil }

    func waitForLoop() async { await loop?.value }

    func nextBoundary(after time: Date) -> Date {
        // DEFAULT: D-068
        let length = Self.windowLength
        return Date(timeIntervalSince1970: ((time.timeIntervalSince1970 / length).rounded(.down) + 1) * length)
    }

    private func runLoop(generation: Int) async {
        while !Task.isCancelled, generation == loopGeneration, let start = windowStart {
            let boundary = nextBoundary(after: start)
            do { try await sleepUntil(boundary) } catch { return }
            if Task.isCancelled || generation != loopGeneration { return }
            await closeWindow(at: boundary, generation: generation)
        }
    }

    /// Cancels the loop and waits for a close that it has started. Actors are reentrant, so start and stop
    /// must not run their own work while a close is suspended (check 2).
    private func endLoop() async {
        loopGeneration += 1
        let old = loop
        loop = nil
        old?.cancel()
        await old?.value
    }

    private func close(window: DateInterval, carryOver: Bool, nextWindowStart: Date?) async {
        let sensors = running
        let starts = sensorStart
        sensorStart = [:]
        windowStart = nextWindowStart
        var inputs: [(any FeatureExtractor, [SensorSample], DateInterval)] = []
        for sensor in sensors.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let extractor = extractors[sensor] else { continue }
            let own = DateInterval(start: min(window.end, max(window.start, starts[sensor] ?? window.start)), end: window.end)
            inputs.append((extractor, await buffer.samples(for: sensor, in: own), own))
        }
        if let category = Self.lastCategory(in: inputs.first { $0.0.sensor == .appswitch }?.1 ?? []) {
            lastAppCategory = category
        }
        for row in await extractRows(inputs.filter { $0.2.duration >= Self.minimumCoverage }) { await save(row) }
        for sensor in sensors { await buffer.removeSamples(for: sensor, before: window.end) }
        onWindowClosed(window.end)   // the rows are saved
        if carryOver, sensors.contains(.appswitch), let category = lastAppCategory {
            // D-066: the next window starts with the app that is in front.
            await buffer.append(SensorSample(sensor: .appswitch, time: window.end, kind: .appFrontmost, value: category))
        }
    }

    private func acquireLifecycleLock() async {
        if lifecycleGate.tryAcquire() { return }
        await withCheckedContinuation { lifecycleGate.enqueue($0) }
    }

    private func releaseLifecycleLock() {
        lifecycleGate.release()
    }

    private func acquireCloseLock() async {
        if closeGate.tryAcquire() { return }
        await withCheckedContinuation { closeGate.enqueue($0) }
    }

    private func releaseCloseLock() {
        closeGate.release()
    }

    private static func lastCategory(in samples: [SensorSample]) -> Double? {
        samples.last { $0.kind == .appActivated || $0.kind == .appFrontmost }?.value
    }

    /// Each extractor runs on its own background task.
    private func extractRows(_ inputs: [(any FeatureExtractor, [SensorSample], DateInterval)]) async -> [FeatureRow] {
        let calendar = calendar
        return await withTaskGroup(of: FeatureRow.self) { group in
            for (extractor, samples, window) in inputs {
                let offset = calendar.timeZone.secondsFromGMT(for: window.start) / 60
                let day = TellsDay(window.start, calendar: calendar)
                group.addTask {
                    FeatureRow(sensor: extractor.sensor, schemaVersion: extractor.schemaVersion,
                               windowStart: window.start, utcOffsetMinutes: offset, day: day,
                               coverageSeconds: window.duration,
                               values: extractor.extractWindow(samples, window: window))
                }
            }
            var rows: [FeatureRow] = []
            for await row in group { rows.append(row) }
            return rows
        }
    }

    private func save(_ row: FeatureRow) async {
        do { try await retryWrite { try await store.save(row) } } catch { onSaveFailure(error) }
    }
}
