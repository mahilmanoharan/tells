import AppKit
import CompanionUI
import Foundation
import Testing
import TellsCore
@testable import Tells

private struct AppSeededRNG {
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

@MainActor
struct AppPropertyFuzzTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    @Test func fuzzAppModelPauseStopDriftAndDeleteAllInvariants() async throws {
        var rng = AppSeededRNG(seed: 0xA99F_0221)
        let suiteName = "tells.appfuzz.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var now = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 12))!
        let nudge = NudgeCoordinator(defaults: defaults, calendar: Self.utc, isFullScreen: { false })
        actor FuzzHub: CollectionControlling {
            func run() async {}
            func setPaused(_ paused: Bool) async {}
            func retryUnstarted() async {}
            func hasUnstartedSensors() async -> Bool { false }
            nonisolated func setKeyboardSuppressed(_ value: Bool) {}
            func clearBufferedData() async {}
        }
        let model = AppModel(now: { now }, calendar: Self.utc, hub: FuzzHub(), nudge: nudge)
        let store = InMemoryFeatureStore()
        model.store = store
        model.driftDetector = DriftDetector(store: store, calendar: Self.utc)
        model.startCollection()
        defer { model.stopCollection() }

        var sleeping = false
        var displayOff = false
        var sessionOut = false
        let switchCount = try #require(FeatureName("appswitch.switch_count"))

        for _ in 0..<120 {
            now = now.addingTimeInterval(TimeInterval(rng.int(in: 30...600)))
            switch rng.int(in: 0...7) {
            case 0: model.pauseUntilResumed()
            case 1: model.resume()
            case 2:
                sleeping.toggle()
                NSWorkspace.shared.notificationCenter.post(
                    name: sleeping ? NSWorkspace.willSleepNotification : NSWorkspace.didWakeNotification, object: nil)
            case 3:
                displayOff.toggle()
                NSWorkspace.shared.notificationCenter.post(
                    name: displayOff ? NSWorkspace.screensDidSleepNotification : NSWorkspace.screensDidWakeNotification, object: nil)
            case 4:
                sessionOut.toggle()
                NSWorkspace.shared.notificationCenter.post(
                    name: sessionOut ? NSWorkspace.sessionDidResignActiveNotification : NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
            case 5:
                let count = Double(rng.int(in: 0...25))
                try await store.save(FeatureRow(
                    sensor: .appswitch, schemaVersion: 1, windowStart: now.addingTimeInterval(-300),
                    utcOffsetMinutes: 0, day: model.today, coverageSeconds: 300, values: [switchCount: count]))
            case 6:
                model.nudge.setEnabled(rng.int(in: 0...1) == 1)
            default:
                defaults.set(20261122, forKey: "tells.youVsMac.forecastDay")
                defaults.set("fewerSwitches", forKey: "tells.experiment.change")
                try await model.deleteAllData(defaults: defaults)
                #expect(defaults.object(forKey: "tells.youVsMac.forecastDay") == nil)
                #expect(defaults.object(forKey: "tells.experiment.change") == nil)
                #expect(model.nudge.periods(today: model.today).isEmpty)
            }

            await model.refreshCompanionState()
            if model.isPaused || sleeping || displayOff || sessionOut {
                #expect(model.companionState == .asleep)
            }
        }
    }

    @Test func fuzzNudgeNoticeSpacingAndExperienceStorageRegistry() throws {
        var rng = AppSeededRNG(seed: 0x4AD6_E001)
        let suiteName = "tells.nudgefuzz.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let nudge = NudgeCoordinator(defaults: defaults, calendar: Self.utc, isFullScreen: { false })
        let quiet = QuietHours(startMinute: 22 * 60, endMinute: 7 * 60)
        nudge.setQuietHours(quiet)

        var clock = Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 0))!
        var lastAllowed: Date?
        for _ in 0..<200 {
            clock = clock.addingTimeInterval(TimeInterval(rng.int(in: 60...2400)))
            let claimed = nudge.claimNotice(now: clock)
            if claimed {
                #expect(!(quiet?.contains(clock, calendar: Self.utc) ?? false))
                if let prev = lastAllowed {
                    #expect(clock.timeIntervalSince(prev) >= NudgeCoordinator.noticeSpacing)
                }
                lastAllowed = clock
            }
        }

        // Verify ExperienceStorage.clearAll clears all persisted experience keys in one call.
        defaults.set(3, forKey: "tells.youVsMac.real.you")
        defaults.set("bedtime", forKey: "tells.experiment.change")
        ExperienceStorage.clearAll(defaults: defaults)
        #expect(defaults.object(forKey: "tells.youVsMac.real.you") == nil)
        #expect(defaults.object(forKey: "tells.experiment.change") == nil)
    }
}
