import Observation
import SwiftUI
import TellsCore

/// The text of the check-in view. One place. No medical words, "predicts" and not "causes" (design/experiences.md 1.1).
public enum CheckInText {
    public static let title = "Check in"
    public static let intro = "Rate at least one item. The practice model predicts only your energy score."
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

public enum CheckInError: Error { case dayChanged, changedElsewhere }

/// The state of one check-in form. Scores are 1 to 5. An absent item is skipped.
@Observable
@MainActor
public final class CheckInModel {
    public static let scale = 1...5

    public private(set) var scores: [CheckInItem: Int]
    public private(set) var isSaved = false
    public private(set) var errorMessage: String?
    public private(set) var isSaving = false
    public var saveFailed: Bool { errorMessage != nil }
    private var existing: CheckIn?
    private var loaded = false
    private var edited: Set<CheckInItem> = []
    public var isEditing: Bool { existing != nil }
    public var dateText: String {
        let day = context.today.yyyymmdd
        return String(format: "%04d-%02d-%02d", day / 10000, day / 100 % 100, day % 100)
    }

    /// Load once. A selection made during the read takes precedence.
    public func load() async {
        guard !loaded else { return }
        do {
            let row = try await context.store.checkIns(context.today...context.today).first
            guard !loaded else { return }
            existing = row
            for (item, score) in row?.scores ?? [:] where !edited.contains(item) { scores[item] = score }
            loaded = true
        } catch {
            errorMessage = "Could not read the saved scores. Try again."
        }
    }

    var removesScore: Bool {
        existing?.scores.keys.contains { scores[$0] == nil } ?? false
    }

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
        guard !isSaving, Self.scale.contains(score) else { return }
        edited.insert(item)
        isSaved = false
        scores[item] = scores[item] == score ? nil : score
    }

    /// Save needs at least one score. An empty check-in has no use.
    // DEFAULT: D-075
    public var canSave: Bool { !scores.isEmpty && !isSaving && !edited.isEmpty }

    // DEFAULT: D-113
    public func save(confirmRemoval: Bool = false) async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }
        await load()
        guard loaded, confirmRemoval || !removesScore else { return }
        do {
            let current = try await context.store.checkIns(context.today...context.today).first
            guard current == existing else { throw CheckInError.changedElsewhere }
            let checkIn = CheckIn(day: context.today, savedAt: now(), scores: scores)
            try await context.saveCheckIn(checkIn)
            existing = checkIn
            edited.removeAll()
            isSaved = true
            errorMessage = nil
            onSaved()
        } catch CheckInError.dayChanged {
            errorMessage = "The date changed. Reopen the form."
        } catch CheckInError.changedElsewhere {
            errorMessage = "Scores changed. Reopen the form."
        } catch {
            errorMessage = CheckInText.failed
        }
    }
}

public struct CheckInView: View {
    @State private var model: CheckInModel
    @State private var confirmRemoval = false
    private let showsHeaderAndBackground: Bool

    public init(model: CheckInModel, showsHeaderAndBackground: Bool = true) {
        _model = State(initialValue: model)
        self.showsHeaderAndBackground = showsHeaderAndBackground
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeaderAndBackground {
                TellsExperienceHeader(
                    glyph: "",
                    title: CheckInText.title,
                    subtitle: model.dateText,
                    tint: .primary
                )
                .padding(.horizontal, 20)
                .padding(.top, 16)
            }

            VStack(alignment: .leading, spacing: 14) {
                Text(CheckInText.intro)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(CheckInItem.allCases.enumerated()), id: \.element) { index, item in
                        itemRow(item)
                        if index < CheckInItem.allCases.count - 1 {
                            Divider()
                        }
                    }
                }
            }
            .padding(.horizontal, showsHeaderAndBackground ? 20 : 2)
            .padding(.vertical, 14)

            Spacer(minLength: 0)

            Divider()

            HStack(spacing: 10) {
                if model.isSaved {
                    Text(CheckInText.saved)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else if let message = model.errorMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                }
                Spacer()
                Button(model.isEditing ? "Update check-in" : CheckInText.save) {
                    if model.removesScore { confirmRemoval = true }
                    else { Task { await model.save() } }
                }
                .alert("Remove the cleared scores?", isPresented: $confirmRemoval) {
                    Button("Remove and Save", role: .destructive) { Task { await model.save(confirmRemoval: true) } }
                    Button("Cancel", role: .cancel) {}
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSave)
                .accessibilityIdentifier("tells.checkin.save")
            }
            .padding(.horizontal, showsHeaderAndBackground ? 20 : 2)
            .padding(.vertical, 10)
        }
        .task { await model.load() }
        .frame(width: showsHeaderAndBackground ? 400 : nil)
        .background {
            if showsHeaderAndBackground {
                TellsAmbientBackground(tint: .primary)
            }
        }
    }

    private func itemRow(_ item: CheckInItem) -> some View {
        let score = model.scores[item]
        let anchors = scaleAnchors(for: item)
        return VStack(alignment: .leading, spacing: 6) {
            TellsSectionLabel(CheckInText.label(item))

            TellsScalePicker(
                selected: score,
                tint: .primary,
                accessibilityPrefix: CheckInText.label(item)
            ) { value in
                model.select(value, for: item)
            }

            HStack {
                Text(anchors.low)
                Spacer()
                Text(anchors.high)
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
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
