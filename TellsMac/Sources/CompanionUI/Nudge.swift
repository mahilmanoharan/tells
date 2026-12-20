import AppKit
import Foundation
import Observation
import SwiftUI
import TellsCore

/// The text of "In-the-moment nudge" (design/experiences.md Section 9).
/// No medical words. "Predicts", not "causes" (design/experiences.md 1.1).
public enum NudgeText {
    public static let name = "In-the-moment nudge"
    public static let practiceBanner = "Practice mode. The Mac guess comes from a test model."
    public static let unreadable = "Tells could not read your data. Try again later."
    public static let noKeyboard = "This Mac does not have a keyboard."
    public static let openPermissions = "Open permissions"
    public static let intro = "When your typing rhythm moves out of your usual range, Sprout shows it with its look."
    public static let nudgeSwitch = "Nudge"
    public static let sensitivity = "Sensitivity"
    public static let quietHours = "Quiet hours"
    public static let quietHoursNote = "Sprout plays no notice motion in these hours. Its look still shows the drift."
    public static let quietFrom = "From"
    public static let quietTo = "To"
    public static let timelineLabel = "Your typing rhythm was outside your usual range."
    public static let noPeriods = "No drift periods today."
    public static let now = "now"

    public static func learning(have: Int, need: Int) -> String {
        "Tells is learning your usual rhythm. \(min(have, need)) of \(need) days."
    }

    public static func needsPermission(_ kind: PermissionKind) -> String {
        switch kind {
        case .inputMonitoring: "Tells needs Input Monitoring for this."
        case .microphone: "Tells needs Microphone for this."
        case .bluetooth: "Tells needs Bluetooth for this."
        }
    }

    public static func sensitivityName(_ value: DriftSensitivity) -> String {
        switch value {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    public static func periodCount(_ count: Int) -> String {
        "\(count) drift \(count == 1 ? "period" : "periods") today"
    }

    /// The 24 hour clock time in `calendar`, for example "14:05".
    public static func time(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    public static func minuteText(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60 % 24, minute % 60) }

    public static func periodLine(_ period: DriftPeriod, calendar: Calendar) -> String {
        let end = period.end.map { time($0, calendar: calendar) } ?? now
        return "\(time(period.start, calendar: calendar)) to \(end)"
    }
}

/// A span of local clock time (design/experiences.md Section 9). It can pass midnight.
public struct QuietHours: Equatable, Sendable {
    public let startMinute: Int
    public let endMinute: Int

    /// nil if a minute is not in 0...1439, or if the start equals the end (an empty span).
    public init?(startMinute: Int, endMinute: Int) {
        guard (0..<1_440).contains(startMinute), (0..<1_440).contains(endMinute), startMinute != endMinute else { return nil }
        self.startMinute = startMinute
        self.endMinute = endMinute
    }

    // DEFAULT: D-104
    public static let suggested = QuietHours(startMinute: 22 * 60, endMinute: 7 * 60)

    public func contains(minuteOfDay minute: Int) -> Bool {
        startMinute < endMinute ? (startMinute <= minute && minute < endMinute) : (minute >= startMinute || minute < endMinute)
    }

    /// Quiet hours use the local clock time (DEC-19).
    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return contains(minuteOfDay: (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }
}

/// The nudge settings in `UserDefaults`: 4 small values, no text (SPEC.md Section 4.1).
public struct NudgeSettings: Equatable, Sendable {
    // DEFAULT: D-103
    public var isEnabled = true
    public var sensitivity = DriftSensitivity.medium
    public var quietHours: QuietHours?

    public init(isEnabled: Bool = true, sensitivity: DriftSensitivity = .medium, quietHours: QuietHours? = nil) {
        self.isEnabled = isEnabled
        self.sensitivity = sensitivity
        self.quietHours = quietHours
    }

    public enum Key {
        static let enabled = "tells.nudge.enabled"
        static let sensitivity = "tells.nudge.sensitivity"
        static let quietStart = "tells.nudge.quietStart"
        static let quietEnd = "tells.nudge.quietEnd"
        public static let all = [enabled, sensitivity, quietStart, quietEnd]
    }

    public static func load(from defaults: UserDefaults) -> NudgeSettings {
        var settings = NudgeSettings()
        if defaults.object(forKey: Key.enabled) != nil { settings.isEnabled = defaults.bool(forKey: Key.enabled) }
        if let raw = defaults.string(forKey: Key.sensitivity), let value = DriftSensitivity(rawValue: raw) {
            settings.sensitivity = value
        }
        if defaults.object(forKey: Key.quietStart) != nil, defaults.object(forKey: Key.quietEnd) != nil {
            settings.quietHours = QuietHours(startMinute: defaults.integer(forKey: Key.quietStart),
                                             endMinute: defaults.integer(forKey: Key.quietEnd))
        }
        return settings
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(isEnabled, forKey: Key.enabled)
        defaults.set(sensitivity.rawValue, forKey: Key.sensitivity)
        if let quietHours {
            defaults.set(quietHours.startMinute, forKey: Key.quietStart)
            defaults.set(quietHours.endMinute, forKey: Key.quietEnd)
        } else {
            defaults.removeObject(forKey: Key.quietStart)
            defaults.removeObject(forKey: Key.quietEnd)
        }
    }
}

/// The start and end of one drift. Times only, in memory (design/experiences.md Section 9).
public struct DriftPeriod: Equatable, Sendable, Identifiable {
    public let start: Date
    public var end: Date?
    public init(start: Date, end: Date?) {
        self.start = start
        self.end = end
    }
    public var id: TimeInterval { start.timeIntervalSince1970 }
}

/// Keeps the nudge settings, today's drift periods and the notice rate limit. It has no timer and no task.
/// The app calls it when the drift state changes (D-092), so it adds no idle work (check 8).
@Observable
@MainActor
public final class NudgeCoordinator {
    /// One notice in 60 minutes (design/experiences.md Section 9).
    // DEFAULT: D-105
    public static let noticeSpacing: TimeInterval = 3_600

    public private(set) var settings: NudgeSettings
    public private(set) var periods: [DriftPeriod] = []

    /// The app sets this to give a new sensitivity to the detector, and to refresh the companion.
    @ObservationIgnored public var onSettingsChange: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let isFullScreen: @MainActor () -> Bool
    @ObservationIgnored private var periodsDay: TellsDay?
    @ObservationIgnored private var isDrifting = false
    @ObservationIgnored private var lastNotice: Date?

    public init(defaults: UserDefaults = .standard, calendar: Calendar = .current,
                isFullScreen: @escaping @MainActor () -> Bool = NudgeCoordinator.systemFullScreen) {
        self.defaults = defaults
        self.calendar = calendar
        self.isFullScreen = isFullScreen
        settings = NudgeSettings.load(from: defaults)
    }

    /// True while an app shows a full-screen space. A public API, read only when a drift starts.
    // DEFAULT: D-106
    public static func systemFullScreen() -> Bool {
        NSApplication.shared.currentSystemPresentationOptions.contains(.fullScreen)
    }

    // MARK: Settings

    public func setEnabled(_ value: Bool) { change { $0.isEnabled = value } }
    public func setSensitivity(_ value: DriftSensitivity) { change { $0.sensitivity = value } }
    public func setQuietHours(_ value: QuietHours?) { change { $0.quietHours = value } }

    private func change(_ edit: (inout NudgeSettings) -> Void) {
        var next = settings
        edit(&next)
        guard next != settings else { return }
        settings = next
        next.save(to: defaults)
        onSettingsChange?()
    }

    /// "Delete all data" (SPEC.md 4.3): the 4 keys leave `defaults`, and the memory goes back to the start.
    public static func clearStoredState(defaults: UserDefaults) {
        for key in NudgeSettings.Key.all { defaults.removeObject(forKey: key) }
    }

    public func resetAll(defaults: UserDefaults) {
        Self.clearStoredState(defaults: defaults)
        if defaults !== self.defaults { Self.clearStoredState(defaults: self.defaults) }
        settings = NudgeSettings()
        periods = []
        periodsDay = nil
        isDrifting = false
        lastNotice = nil
        onSettingsChange?()
    }

    // MARK: Drift periods and notice

    /// Today's periods. A period of an earlier Tells day (00:00 midnight, DEC-19) is not there.
    public func periods(today: TellsDay) -> [DriftPeriod] {
        periodsDay == today ? periods : []
    }

    /// Gives the drift state that the detector reports. It keeps a period for each change.
    /// Returns true when a drift just started.
    @discardableResult
    public func recordDrift(isDrifting drifting: Bool, now: Date, today: TellsDay) -> Bool {
        if periodsDay != today {
            periods = []
            periodsDay = today
            // A drift that goes on after the day change starts a new period at this time.
            if isDrifting && drifting { periods.append(DriftPeriod(start: now, end: nil)) }
        }
        guard drifting != isDrifting else { return false }
        isDrifting = drifting
        if drifting {
            periods.append(DriftPeriod(start: now, end: nil))
            return true
        }
        if let index = periods.indices.last, periods[index].end == nil { periods[index].end = now }
        return false
    }

    /// True if the notice motion may play now. No notice: the nudge is off, quiet hours, a full-screen app,
    /// or a notice in the last 60 minutes. It changes nothing.
    public func canPlayNotice(now: Date) -> Bool {
        guard settings.isEnabled else { return false }
        if let quiet = settings.quietHours, quiet.contains(now, calendar: calendar) { return false }
        if let last = lastNotice, now.timeIntervalSince(last) < Self.noticeSpacing, now >= last { return false }
        return !isFullScreen()
    }

    /// Starts the 60 minute wait. The app calls it only after the companion played the notice.
    public func markNoticePlayed(at now: Date) { lastNotice = now }

    /// `canPlayNotice` and, when true, `markNoticePlayed`.
    public func claimNotice(now: Date) -> Bool {
        guard canPlayNotice(now: now) else { return false }
        markNoticePlayed(at: now)
        return true
    }
}

// MARK: Timeline

enum NudgeTimeline {
    /// 0 at 00:00 local time (DEC-19), up to 1 at 00:00 the next day.
    static func fraction(of date: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return Double(((minutes - TypingDay.dayStartMinutes) % 1_440 + 1_440) % 1_440) / 1_440
    }

    /// The span of a period on the timeline. An open period ends at `now`. A span that passes 00:00 ends at 1.
    static func span(_ period: DriftPeriod, now: Date, calendar: Calendar) -> (from: Double, to: Double) {
        let from = fraction(of: period.start, calendar: calendar)
        let to = fraction(of: period.end ?? now, calendar: calendar)
        return (from, max(from, to))
    }
}

// MARK: Data

/// The days before today with a usable typing day (12 or more typing windows, D-027). The baseline needs 3.
enum NudgeLoader {
    // DEFAULT: D-029
    static let neededDays = 3

    static func usableDays(in context: InsightContext) async throws -> Int {
        let oldest = context.today.adding(days: -Retention.days)
        let rows = try await context.store.featureRows(
            .keyboard, in: TypingSoundLoader.interval(from: oldest, to: context.today))
        let days = TypingDay.group(rows)
        return days.values.filter { $0.day < context.today && $0.day >= oldest && $0.isUsable }.count
    }
}

/// The state of one open "In-the-moment nudge" view.
@Observable
@MainActor
final class NudgeModel {
    enum Phase: Equatable {
        case loading
        case unreadable
        case permission(PermissionKind)
        case notOnThisMac
        case loaded(usableDays: Int)
    }

    private(set) var phase = Phase.loading
    let isPractice: Bool
    let coordinator: NudgeCoordinator
    let today: TellsDay
    let calendar: Calendar

    @ObservationIgnored private let context: InsightContext
    @ObservationIgnored private let availability: @MainActor () -> SensorAvailability
    @ObservationIgnored let openPermissions: @MainActor () -> Void
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    var currentLoadTask: Task<Void, Never>? { loadTask }

    init(context: InsightContext, coordinator: NudgeCoordinator, calendar: Calendar,
         availability: @escaping @MainActor () -> SensorAvailability, openPermissions: @escaping @MainActor () -> Void) {
        self.context = context
        self.coordinator = coordinator
        self.calendar = calendar
        self.availability = availability
        self.openPermissions = openPermissions
        isPractice = context.model.isMock
        today = context.today
    }

    func start() {
        guard !isStopped else { return }
        loadTask?.cancel()
        generation += 1
        let mine = generation
        loadTask = Task { [weak self] in await self?.load(generation: mine) }
    }

    /// Ends all Task work. A late result changes nothing. The experience has no audio and no haptics.
    func stop() {
        isStopped = true
        generation += 1
        loadTask?.cancel()
        loadTask = nil
    }

    var periods: [DriftPeriod] { coordinator.periods(today: today) }
    var settings: NudgeSettings { coordinator.settings }

    func setEnabled(_ value: Bool) {
        guard !isStopped else { return }
        coordinator.setEnabled(value)
    }

    func setSensitivity(_ value: DriftSensitivity) {
        guard !isStopped else { return }
        coordinator.setSensitivity(value)
    }

    func setQuietHours(_ value: QuietHours?) {
        guard !isStopped else { return }
        coordinator.setQuietHours(value)
    }

    private func isCurrent(_ mine: Int) -> Bool { !isStopped && !Task.isCancelled && mine == generation }

    private func load(generation mine: Int) async {
        switch availability() {
        case .permissionDenied(let kind), .permissionNotAsked(let kind):
            if isCurrent(mine) { phase = .permission(kind) }
            return
        case .notOnThisMac:
            if isCurrent(mine) { phase = .notOnThisMac }
            return
        case .available, .disabledByFlag:
            break
        }
        do {
            let days = try await NudgeLoader.usableDays(in: context)
            if isCurrent(mine) { phase = .loaded(usableDays: days) }
        } catch {
            if isCurrent(mine) { phase = .unreadable }
        }
    }
}

struct NudgeView: View {
    let model: NudgeModel

    var body: some View {
        let tint = TellsExperienceTheme.accent(for: "nudge")
        VStack(alignment: .leading, spacing: 0) {
            TellsExperienceHeader(
                glyph: "",
                title: NudgeText.name,
                subtitle: TellsExperienceTheme.subtitle(for: "nudge"),
                tint: tint
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.isPractice {
                        TellsPracticeBadge(text: NudgeText.practiceBanner)
                    }
                    content
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .background { TellsAmbientBackground(tint: tint) }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unreadable:
            Text(NudgeText.unreadable).font(.system(size: 12)).foregroundStyle(.secondary)
        case .permission(let kind):
            VStack(alignment: .leading, spacing: 10) {
                Text(NudgeText.needsPermission(kind)).font(.system(size: 12))
                Button(NudgeText.openPermissions) { model.openPermissions() }
                    .buttonStyle(.borderedProminent)
            }
        case .notOnThisMac:
            Text(NudgeText.noKeyboard).font(.system(size: 12)).foregroundStyle(.secondary)
        case .loaded(let days):
            if days < NudgeLoader.neededDays {
                Text(NudgeText.learning(have: days, need: NudgeLoader.neededDays))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Text(NudgeText.intro)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Divider()
            settingsSection
            Divider()
            timeline
        }
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TellsSectionLabel("Settings")
            Toggle(NudgeText.nudgeSwitch, isOn: Binding(get: { model.settings.isEnabled }, set: { model.setEnabled($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
            Picker(NudgeText.sensitivity, selection: Binding(get: { model.settings.sensitivity }, set: { model.setSensitivity($0) })) {
                ForEach(DriftSensitivity.allCases, id: \.self) { Text(NudgeText.sensitivityName($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            Toggle(NudgeText.quietHours, isOn: Binding(
                get: { model.settings.quietHours != nil },
                set: { model.setQuietHours($0 ? QuietHours.suggested : nil) }))
                .toggleStyle(.switch)
                .controlSize(.small)
            if let quiet = model.settings.quietHours {
                HStack {
                    timePicker(NudgeText.quietFrom, minute: quiet.startMinute) { QuietHours(startMinute: $0, endMinute: quiet.endMinute) }
                    timePicker(NudgeText.quietTo, minute: quiet.endMinute) { QuietHours(startMinute: quiet.startMinute, endMinute: $0) }
                }
                Text(NudgeText.quietHoursNote).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    private func timePicker(_ title: String, minute: Int, make: @escaping (Int) -> QuietHours?) -> some View {
        let start = calendarStartOfDay
        return DatePicker(title, selection: Binding(
            get: { model.calendar.date(byAdding: .minute, value: minute, to: start) ?? start },
            set: { date in
                let parts = model.calendar.dateComponents([.hour, .minute], from: date)
                let picked = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                // An equal start and end is an empty span, so the old value stays.
                if let next = make(picked) { model.setQuietHours(next) }
            }), displayedComponents: .hourAndMinute)
    }

    private var calendarStartOfDay: Date { model.calendar.startOfDay(for: Date()) }

    private var timeline: some View {
        let periods = model.periods
        let calendar = model.calendar
        return VStack(alignment: .leading, spacing: 6) {
            TellsSectionLabel(NudgeText.timelineLabel)
            Canvas { graphics, size in
                graphics.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4), with: .color(.primary.opacity(0.05)))
                for period in periods {
                    let span = NudgeTimeline.span(period, now: Date(), calendar: calendar)
                    let x = span.from * size.width
                    let rect = CGRect(x: x, y: 2, width: max(3, (span.to - span.from) * size.width), height: size.height - 4)
                    graphics.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.primary))
                }
            }
            .frame(height: 24)
            .accessibilityLabel(NudgeText.timelineLabel)
            HStack {
                Text("00:00"); Spacer(); Text("12:00"); Spacer(); Text("00:00")
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.tertiary)
            if periods.isEmpty {
                Text(NudgeText.noPeriods).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text(NudgeText.periodCount(periods.count)).font(.system(size: 11, weight: .medium))
                ForEach(periods) { Text(NudgeText.periodLine($0, calendar: calendar)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Menu item 7 (design/experiences.md Section 9).
// DEFAULT: D-107
@MainActor
public final class NudgeExperience: InsightExperience {
    public let id = "nudge"
    public let displayName = NudgeText.name
    public let glyph = "bell"
    public let menuOrder = 7

    private let coordinator: NudgeCoordinator
    private let calendar: Calendar
    private let availability: @MainActor () -> SensorAvailability
    private let openPermissions: @MainActor () -> Void
    private var model: NudgeModel?
    var currentModel: NudgeModel? { model }

    /// `keyboardAvailability` tells if the keyboard sensor has its permission. `openPermissions` opens the permission screen.
    public init(coordinator: NudgeCoordinator, calendar: Calendar = .current,
                keyboardAvailability: @escaping @MainActor () -> SensorAvailability = { .available },
                openPermissions: @escaping @MainActor () -> Void = {}) {
        self.coordinator = coordinator
        self.calendar = calendar
        availability = keyboardAvailability
        self.openPermissions = openPermissions
    }

    /// This experience shows no prediction, so it has no check-in gate (design/experiences.md 1.6).
    /// A missing permission comes first, then not enough data, then practice or ready.
    public func state(in context: InsightContext) async -> ExperienceState {
        switch availability() {
        case .permissionDenied(let kind), .permissionNotAsked(let kind): return .permissionDenied(kind)
        case .notOnThisMac: return .notOnThisMac(hardware: "keyboard")
        case .available, .disabledByFlag: break
        }
        let base: ExperienceState = context.model.isMock ? .practice : .ready
        guard let days = try? await NudgeLoader.usableDays(in: context) else { return base }
        if days < NudgeLoader.neededDays {
            return .notEnoughData(have: days, need: NudgeLoader.neededDays, unit: "days")
        }
        return base
    }

    public func makeView(in context: InsightContext) -> AnyView {
        model?.stop()
        let model = NudgeModel(context: context, coordinator: coordinator, calendar: calendar,
                               availability: availability, openPermissions: openPermissions)
        self.model = model
        model.start()
        return AnyView(NudgeView(model: model))
    }

    /// Ends all Task work. The experience has no audio and no haptics. The settings stay.
    public func stop() {
        model?.stop()
        model = nil
    }
}
