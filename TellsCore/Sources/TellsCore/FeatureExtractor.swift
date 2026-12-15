import Foundation

public protocol FeatureExtractor: Sendable {
    var sensor: SensorID { get }
    var schemaVersion: Int { get }
    var windowFeatures: [FeatureName] { get }
    var dayFeatures: [FeatureName] { get }
    /// Sensors whose rows this extractor needs when computing `extractDay`.
    var requiredDaySensors: Set<SensorID> { get }
    /// Pure function. Samples are in time order and inside `window`.
    func extractWindow(_ samples: [SensorSample], window: DateInterval) -> FeatureVector
    /// Pure function. Rows of `requiredDaySensors` from 18:00 on day-1 to 00:00 on day+1 (DEC-19).
    func extractDay(_ rows: [FeatureRow], day: TellsDay) -> FeatureVector
}

public extension FeatureExtractor {
    var requiredDaySensors: Set<SensorID> { [sensor] }
}
