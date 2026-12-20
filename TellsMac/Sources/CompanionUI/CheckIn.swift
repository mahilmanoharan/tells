import Observation
import SwiftUI
import TellsCore

/// The text of the check-in view. One place. No medical words, "predicts" and not "causes" (design/experiences.md 1.1).
public enum CheckInText {
    public static let title = "Check in"
    public static let intro = "Tells predicts these scores from how you use your Mac. Your check-in comes first. You can skip any item."
    public static let save = "Save check-in"
    public static let saved = "Your check-in is saved."
    public static let failed = "Tells could not save your check-in. Try again."

    public static func label(_ item: CheckInItem) -> String {
        switch item {
        case .energy: "Energy"
        case .mood: "Mood"
        case .social: "Social connection"
        }
    }
}

/// The state of one check-in form. Scores are 1 to 5. An absent item is skipped.
@Observable
@MainActor
public final class CheckInModel {
    public static let scale = 1...5

    public private(set) var scores: [CheckInItem: Int]
    public private(set) var isSaved = false
    public private(set) var saveFailed = false

    @ObservationIgnored private let context: InsightContext
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let onSaved: () -> Void

    public init(context: InsightContext, now: @escaping () -> Date = { Date() }, onSaved: @escaping () -> Void = {}) {
        self.context = context
        self.now = now
        self.onSaved = onSaved
        scores = [:]
    }

    /// Selects `score` for `item`. Selecting the same score again skips the item.
    // DEFAULT: D-074
    public func select(_ score: Int, for item: CheckInItem) {
        guard Self.scale.contains(score) else { return }
        isSaved = false
        scores[item] = scores[item] == score ? nil : score
    }

    /// Save needs at least one score. An empty check-in has no use.
    // DEFAULT: D-075
    public var canSave: Bool { !scores.isEmpty }

    /// Saves the check-in for today. It replaces an earlier check-in of the same day.
    public func save() async {
        guard canSave else { return }
        let checkIn = CheckIn(day: context.today, savedAt: now(), scores: scores)
        do {
            try await context.saveCheckIn(checkIn)
            isSaved = true
            saveFailed = false
            onSaved()
        } catch {
            saveFailed = true
        }
    }
}

public struct CheckInView: View {
    @State private var model: CheckInModel
    private let showsHeaderAndBackground: Bool

    public init(model: CheckInModel, showsHeaderAndBackground: Bool = true) {
        _model = State(initialValue: model)
        self.showsHeaderAndBackground = showsHeaderAndBackground
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeaderAndBackground {
                TellsExperienceHeader(
                    glyph: "leaf.circle.fill",
                    title: CheckInText.title,
                    subtitle: "Quick daily pulse · skip anything you like",
                    tint: .mint
                )
            }

            Text(CheckInText.intro)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                ForEach(CheckInItem.allCases, id: \.self) { item in
                    itemCard(item)
                }
            }

            HStack(spacing: 10) {
                if model.isSaved {
                    Label(CheckInText.saved, systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                } else if model.saveFailed {
                    Label(CheckInText.failed, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
                Spacer()
                Button {
                    Task { await model.save() }
                } label: {
                    Text(CheckInText.save)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.mint)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
                .accessibilityIdentifier("tells.checkin.save")
            }
        }
        .padding(showsHeaderAndBackground ? 18 : 4)
        .frame(width: showsHeaderAndBackground ? 400 : nil)
        .background {
            if showsHeaderAndBackground {
                TellsAmbientBackground(tint: .mint)
            }
        }
    }

    private func itemCard(_ item: CheckInItem) -> some View {
        let tint = tintColor(for: item)
        let score = model.scores[item]
        let anchors = scaleAnchors(for: item)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol(for: item))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 22, height: 22)
                    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(CheckInText.label(item))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(score.map { "\($0) / 5" } ?? "Optional")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(score == nil ? Color.secondary : tint)
                    .monospacedDigit()
            }

            TellsScalePicker(
                selected: score,
                tint: tint,
                accessibilityPrefix: CheckInText.label(item)
            ) { value in
                model.select(value, for: item)
            }

            HStack {
                Text(anchors.low)
                Spacer()
                Text(anchors.high)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .tellsGlassCard(cornerRadius: 14, padding: 12, tint: score == nil ? nil : tint)
    }

    private func tintColor(for item: CheckInItem) -> Color {
        switch item {
        case .energy: .orange
        case .mood: .mint
        case .social: .cyan
        }
    }

    private func symbol(for item: CheckInItem) -> String {
        switch item {
        case .energy: "bolt.fill"
        case .mood: "sun.max.fill"
        case .social: "person.2.fill"
        }
    }

    private func scaleAnchors(for item: CheckInItem) -> (low: String, high: String) {
        switch item {
        case .energy: ("Low", "High")
        case .mood: ("Low", "Great")
        case .social: ("Solo", "Connected")
        }
    }
}

/// Whether today's check-in is saved. A read error is its own state and counts as not open.
public enum CheckInGateState: Sendable, Equatable {
    case saved
    case notSaved
    case unreadable
}

/// Today's prediction shows only after today's check-in is saved (design/experiences.md 1.6, PLAN.md 4.4).
public enum PredictionGate {
    public static let unreadableText = "Tells could not read your check-in. Try again later."

    public static func state(in context: InsightContext) async -> CheckInGateState {
        do {
            let saved = try await context.store.checkIns(context.today...context.today)
            return saved.isEmpty ? .notSaved : .saved
        } catch {
            return .unreadable
        }
    }

    /// nil until today's check-in is saved (also when the read fails). Then the model prediction, or nil if the model has none.
    public static func todaysPrediction(
        in context: InsightContext, features: FeatureVector, windowCount: Int
    ) async -> Prediction? {
        guard await state(in: context) == .saved else { return nil }
        return await context.model.predict(features, day: context.today, windowCount: windowCount)
    }
}

/// Shows the check-in view until today's check-in is saved. Then it shows `content`.
/// The owner makes `model` once and passes it in. The view makes no model.
public struct CheckInGateView<Content: View>: View {
    private let context: InsightContext
    private let model: CheckInModel
    private let content: () -> Content
    @State private var state: CheckInGateState?

    public init(context: InsightContext, model: CheckInModel, @ViewBuilder content: @escaping () -> Content) {
        self.context = context
        self.model = model
        self.content = content
    }

    public var body: some View {
        Group {
            if model.isSaved || state == .saved {
                content()
            } else {
                switch state {
                case nil: ProgressView()
                case .unreadable?: Text(PredictionGate.unreadableText).padding(20)
                default: CheckInView(model: model)
                }
            }
        }
        .task { state = await PredictionGate.state(in: context) }
    }
}
