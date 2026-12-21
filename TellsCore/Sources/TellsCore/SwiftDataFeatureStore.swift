import Foundation
import SwiftData
import Synchronization

/// The store on disk (SPEC.md 4.1). All access runs on this actor, not on the main actor.
/// `save` has no suspension point and does not check for cancellation, so a cancelled task still saves its row.
@ModelActor
public actor SwiftDataFeatureStore: FeatureStore {
    // DEFAULT: D-071
    public static var defaultURL: URL {
        URL.applicationSupportDirectory.appending(path: "Tells/Tells.store")
    }

    private static let schema = Schema(versionedSchema: TellsSchemaV1.self)

    /// A store in the file at `url`. The folder is made if it is missing.
    public static func open(at url: URL = defaultURL) throws -> SwiftDataFeatureStore {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try make(ModelConfiguration(schema: schema, url: url))
    }

    /// A store that keeps its values in memory. For tests.
    public static func inMemory() throws -> SwiftDataFeatureStore {
        try make(ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
    }

    /// Core Data is not safe when many containers load from one schema at once (a crash in parallel tests).
    private static let containerLock = Mutex(())

    private static func make(_ configuration: ModelConfiguration) throws -> SwiftDataFeatureStore {
        let container = try containerLock.withLock { _ in
            try ModelContainer(for: schema, migrationPlan: TellsMigrationPlan.self, configurations: configuration)
        }
        return SwiftDataFeatureStore(modelContainer: container)
    }

    // MARK: Save

    /// A failed edit must not become part of a later save on this shared context.
    private func commit(_ changes: () throws -> Void) throws {
        do {
            try changes()
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    public func save(_ row: FeatureRow) async throws {
        try commit {
            modelContext.insert(FeatureRowRecord(
                sensor: row.sensor.rawValue, schemaVersion: row.schemaVersion, windowStart: row.windowStart,
                utcOffsetMinutes: row.utcOffsetMinutes, day: row.day.yyyymmdd, coverageSeconds: row.coverageSeconds,
                values: try Self.encode(row.values)))
        }
    }

    public func save(_ row: DailyRow) async throws {
        try commit { try put(row) }
    }

    public func save(_ summary: DailySummary) async throws {
        try commit { try put(summary) }
    }

    public func saveDay(_ row: DailyRow, summary: DailySummary) async throws {
        try commit {
            try put(row)
            try put(summary)
        }
    }

    private func put(_ row: DailyRow) throws {
        let day = row.day.yyyymmdd
        let versions = Dictionary(uniqueKeysWithValues: row.schemaVersions.map { ($0.key.rawValue, $0.value) })
        let values = try Self.encode(row.values)
        let schema = try JSONEncoder().encode(versions)
        if let record = try modelContext.fetch(FetchDescriptor<DailyRowRecord>(predicate: #Predicate { $0.day == day })).first {
            record.schemaVersions = schema
            record.values = values
        } else {
            modelContext.insert(DailyRowRecord(day: day, schemaVersions: schema, values: values))
        }
    }

    private func put(_ summary: DailySummary) throws {
        let day = summary.day.yyyymmdd
        let values = try Self.encode(summary.values)
        if let record = try modelContext.fetch(FetchDescriptor<DailySummaryRecord>(predicate: #Predicate { $0.day == day })).first {
            record.values = values
        } else {
            modelContext.insert(DailySummaryRecord(day: day, values: values))
        }
    }

    public func save(_ checkIn: CheckIn) async throws {
        let day = checkIn.day.yyyymmdd
        let scores = Dictionary(uniqueKeysWithValues: checkIn.scores.map { ($0.key.rawValue, $0.value) })
        let data = try JSONEncoder().encode(scores)
        try commit {
            if let record = try modelContext.fetch(FetchDescriptor<CheckInRecord>(predicate: #Predicate { $0.day == day })).first {
                record.savedAt = checkIn.savedAt
                record.scores = data
            } else {
                modelContext.insert(CheckInRecord(day: day, savedAt: checkIn.savedAt, scores: data))
            }
        }
    }

    // MARK: Read

    public func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] {
        let start = interval.start, end = interval.end
        let records = try modelContext.fetch(FetchDescriptor<FeatureRowRecord>(
            predicate: #Predicate { $0.windowStart >= start && $0.windowStart <= end },
            sortBy: [SortDescriptor(\.windowStart)]))
        return try records
            .filter { sensor == nil || $0.sensor == sensor?.rawValue }
            .compactMap { record in
                guard let id = SensorID(rawValue: record.sensor) else { return nil }
                return FeatureRow(sensor: id, schemaVersion: record.schemaVersion, windowStart: record.windowStart,
                                  utcOffsetMinutes: record.utcOffsetMinutes, day: TellsDay(yyyymmdd: record.day),
                                  coverageSeconds: record.coverageSeconds, values: try Self.decode(record.values))
            }
    }

    public func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] {
        let low = days.lowerBound.yyyymmdd, high = days.upperBound.yyyymmdd
        return try modelContext.fetch(FetchDescriptor<DailyRowRecord>(
            predicate: #Predicate { $0.day >= low && $0.day <= high }, sortBy: [SortDescriptor(\.day)]))
            .map { record in
                let versions = try JSONDecoder().decode([String: Int].self, from: record.schemaVersions)
                return DailyRow(day: TellsDay(yyyymmdd: record.day),
                                schemaVersions: Dictionary(uniqueKeysWithValues: versions.compactMap { key, value in
                                    SensorID(rawValue: key).map { ($0, value) } }),
                                values: try Self.decode(record.values))
            }
    }

    public func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] {
        let low = days.lowerBound.yyyymmdd, high = days.upperBound.yyyymmdd
        return try modelContext.fetch(FetchDescriptor<DailySummaryRecord>(
            predicate: #Predicate { $0.day >= low && $0.day <= high }, sortBy: [SortDescriptor(\.day)]))
            .map { DailySummary(day: TellsDay(yyyymmdd: $0.day), values: try Self.decode($0.values)) }
    }

    public func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] {
        let low = days.lowerBound.yyyymmdd, high = days.upperBound.yyyymmdd
        return try modelContext.fetch(FetchDescriptor<CheckInRecord>(
            predicate: #Predicate { $0.day >= low && $0.day <= high }, sortBy: [SortDescriptor(\.day)]))
            .map { record in
                let raw = try JSONDecoder().decode([String: Int].self, from: record.scores)
                return CheckIn(day: TellsDay(yyyymmdd: record.day), savedAt: record.savedAt,
                               scores: Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
                                   CheckInItem(rawValue: key).map { ($0, value) } }))
            }
    }

    // MARK: Delete

    public func deleteExpired(today: TellsDay) async throws {
        try commit {
            let limit = today.adding(days: -Retention.days).yyyymmdd   // a day below this is expired
            try modelContext.delete(model: FeatureRowRecord.self, where: #Predicate { $0.day < limit })
            try modelContext.delete(model: DailyRowRecord.self, where: #Predicate { $0.day < limit })
            try modelContext.delete(model: CheckInRecord.self, where: #Predicate { $0.day < limit })
        }
    }

    public func deleteAll() async throws {
        try commit {
            try modelContext.delete(model: FeatureRowRecord.self)
            try modelContext.delete(model: DailyRowRecord.self)
            try modelContext.delete(model: DailySummaryRecord.self)
            try modelContext.delete(model: CheckInRecord.self)
        }
    }

    // MARK: Helpers

    private static func encode(_ vector: FeatureVector) throws -> Data {
        try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: vector.map { ($0.key.rawValue, $0.value) }))
    }

    private static func decode(_ data: Data) throws -> FeatureVector {
        let raw = try JSONDecoder().decode([String: Double].self, from: data)
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in FeatureName(key).map { ($0, value) } })
    }
}
