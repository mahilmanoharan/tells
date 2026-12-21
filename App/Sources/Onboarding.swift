import Foundation
import TellsCore

/// The onboarding text and Settings links. One place (SPEC.md 7).
enum PermissionInfo {
    static let sharedSentence = "When you start collection, Tells measures Mac activity and app categories even without Input Monitoring. It keeps the results on this Mac." // D-044

    static func sentence(for kind: PermissionKind) -> String {
        switch kind {
        case .inputMonitoring:
            "Tells records only the times of your key presses, never which keys you press, to learn your typing rhythm."
        case .microphone:
            "Tells listens for voices and laughter near you, and it deletes each sound sample at once without a recording."
        case .bluetooth:
            "Tells counts the Bluetooth devices near your Mac, and it does not keep their names or IDs."
        }
    }

    static func settingsURL(for kind: PermissionKind) -> URL {
        let pane = switch kind {
        case .inputMonitoring: "Privacy_ListenEvent"
        case .microphone: "Privacy_Microphone"
        case .bluetooth: "Privacy_Bluetooth"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") ?? URL(fileURLWithPath: "/")
    }
}

/// One row of the onboarding screen.
struct PermissionRow: Equatable, Identifiable {
    let kind: PermissionKind
    let sentence: String
    let status: PermissionStatus
    let settingsURL: URL

    var id: PermissionKind { kind }

    var title: String {
        switch kind {
        case .inputMonitoring: "Input Monitoring"
        case .microphone: "Microphone"
        case .bluetooth: "Bluetooth"
        }
    }

    var statusText: String {
        switch status {
        case .granted: "Granted"
        case .denied: "Denied"
        case .notAsked: "Not asked"
        }
    }

    var badgeText: String {
        switch status {
        case .granted: "Access granted"
        case .denied: "Needs permission"
        case .notAsked: "Not requested"
        }
    }

    var symbolName: String {
        switch status {
        case .granted: "checkmark.circle.fill"
        case .denied: "exclamationmark.triangle.fill"
        case .notAsked: "questionmark.circle.fill"
        }
    }

    var buttonTitle: String? {
        switch status {
        case .granted: nil
        case .denied: "Open System Settings"
        case .notAsked: "Allow…"
        }
    }
}

/// Remembers that the onboarding screen was shown.
protocol FirstStartStore: AnyObject {
    var onboardingShown: Bool { get set }
    var collectionState: PauseState? { get set }
}

// DEFAULT: D-059
final class UserDefaultsFirstStartStore: FirstStartStore {
    private let defaults: UserDefaults
    private let key = "collectionOnboardingShown"

    // DEFAULT: D-111
    var collectionState: PauseState? {
        get {
            guard let data = defaults.data(forKey: "collectionState") else { return nil }
            return try? JSONDecoder().decode(PauseState.self, from: data)
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "collectionState") }
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var onboardingShown: Bool {
        get { defaults.bool(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }
}
