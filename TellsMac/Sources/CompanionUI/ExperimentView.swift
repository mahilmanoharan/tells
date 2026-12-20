import Charts
import Observation
import SwiftUI
import TellsCore

/// The state of one open "Experiment" view.
@Observable
@MainActor
final class ExperimentModel {
    enum Phase: Equatable {
        case loading
        case unreadable
        case choose(weekBeforeLabeled: Int)
        case waiting(ExperimentRecord)
        case running(ExperimentRecord, dayNumber: Int, days: [ExperimentDay])
        case notEnough(ExperimentRecord, beforeHave: Int, changeHave: Int, days: [ExperimentDay])
        case result(ExperimentRecord, ExperimentResult, days: [ExperimentDay])
    }

    private(set) var phase = Phase.loading
    private(set) var selected: ExperimentChange?
    let isPractice: Bool
    let target: String

    @ObservationIgnored private let context: InsightContext
    @ObservationIgnored private let storage: ExperimentStorage
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    var currentTask: Task<Void, Never>? { task }

    init(context: InsightContext, storage: ExperimentStorage, preselected: ExperimentChange? = nil) {
        self.context = context
        self.storage = storage
        selected = preselected
        isPractice = context.model.isMock
        target = context.model.target.rawValue
    }

    /// Starts one load. A new load replaces the one that runs.
    func start() {
        guard !isStopped else { return }
        task?.cancel()
        generation += 1
        let mine = generation
        task = Task { [weak self] in await self?.load(generation: mine) }
    }

    /// Ends all Task work. A late result changes nothing.
    func stop() {
        isStopped = true
        generation += 1
        task?.cancel()
        task = nil
    }

    /// The user selects a change. It works only while the list shows.
    func choose(_ change: ExperimentChange) {
        guard !isStopped, case .choose = phase else { return }
        selected = change
    }

    /// Saves the experiment. It starts the next day (design/experiences.md Section 8, step 4).
    // DEFAULT: D-100
    func startExperiment() {
        guard !isStopped, case .choose = phase, let selected else { return }
        storage.purgeExpired(today: context.today)
        storage.save(ExperimentRecord(change: selected, start: context.today.adding(days: 1)))
        start()
    }

    /// "End" at any time. A stopped experiment shows no result.
    func endExperiment() {
        guard !isStopped else { return }
        storage.clear()
        selected = nil
        start()
    }

    /// "Add one more week", one time. It extends the week of change by 7 days.
    func addWeek() {
        guard !isStopped, case .notEnough(let record, _, _, _) = phase, !record.extended else { return }
        storage.save(ExperimentRecord(change: record.change, start: record.start, extended: true))
        start()
    }

    private func isCurrent(_ mine: Int) -> Bool { !isStopped && !Task.isCancelled && mine == generation }

    private func load(generation mine: Int) async {
        storage.purgeExpired(today: context.today)
        let outcome: ExperimentOutcome
        do {
            outcome = try await ExperimentLoader.load(record: storage.record(), in: context)
        } catch {
            if isCurrent(mine) { phase = .unreadable }
            return
        }
        guard isCurrent(mine) else { return }
        switch outcome {
        case .choose(let labeled): phase = .choose(weekBeforeLabeled: labeled)
        case .waiting(let record): phase = .waiting(record)
        case .running(let record, let number, let days): phase = .running(record, dayNumber: number, days: days)
        case .notEnough(let record, let before, let change, let days):
            phase = .notEnough(record, beforeHave: before, changeHave: change, days: days)
        case .result(let record, let result, let days): phase = .result(record, result, days: days)
        }
    }
}

struct ExperimentView: View {
    let model: ExperimentModel

    var body: some View {
        let tint = TellsExperienceTheme.accent(for: "experiment")
        VStack(alignment: .leading, spacing: 0) {
            TellsExperienceHeader(
                glyph: "",
                title: ExperimentText.name,
                subtitle: TellsExperienceTheme.subtitle(for: "experiment"),
                tint: tint
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)

            VStack(alignment: .leading, spacing: 12) {
                if model.isPractice {
                    TellsPracticeBadge(text: ExperimentText.practiceBanner)
                }
                content
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Spacer(minLength: 0)

            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { TellsAmbientBackground(tint: tint) }
    }

    @ViewBuilder private var footerBar: some View {
        switch model.phase {
        case .choose:
            Divider()
            HStack {
                Text("1 Pick a habit  /  2 Run 7 days  /  3 Compare")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(ExperimentText.start) { model.startExperiment() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(model.selected == nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        case .waiting, .running:
            Divider()
            HStack {
                Spacer()
                endButton(ExperimentText.end)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        case .notEnough(let record, _, _, _):
            Divider()
            HStack(spacing: 8) {
                Spacer()
                if !record.extended {
                    Button(ExperimentText.addWeek) { model.addWeek() }
                        .buttonStyle(.borderedProminent)
                }
                endButton(ExperimentText.clearResult)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        case .result:
            Divider()
            HStack {
                Text(ExperimentText.smallTest)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                endButton(ExperimentText.clearResult)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unreadable:
            Text(ExperimentText.unreadable).font(.system(size: 12)).foregroundStyle(.secondary)
        case .choose(let labeled):
            chooseView(labeled: labeled)
        case .waiting(let record):
            VStack(alignment: .leading, spacing: 6) {
                TellsSectionLabel("Scheduled")
                Text(record.change.title).font(.system(size: 14, weight: .semibold))
                Text(ExperimentText.startsTomorrow).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .running(let record, let number, let days):
            VStack(alignment: .leading, spacing: 10) {
                TellsSectionLabel(ExperimentText.dayLine(day: number, of: record.dayCount))
                Text(record.change.title).font(.system(size: 14, weight: .semibold))
                Divider()
                marks(days)
            }
        case .notEnough(_, let before, let change, _):
            Text(ExperimentText.notEnough(beforeHave: before, changeHave: change, need: ExperimentRules.minimumLabeledDays))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        case .result(let record, let result, let days):
            resultView(record: record, result: result, days: days)
        }
    }

    private func endButton(_ title: String) -> some View {
        Button(title) { model.endExperiment() }
            .buttonStyle(.bordered)
    }

    private func chooseView(labeled: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ExperimentText.intro).font(.system(size: 12)).foregroundStyle(.secondary)
            TellsSectionLabel("Habits")
            VStack(spacing: 0) {
                ForEach(Array(ExperimentChange.allCases.enumerated()), id: \.element.id) { index, change in
                    let isSelected = model.selected == change
                    Button { model.choose(change) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            Text(change.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            Spacer()
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(change.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    if index < ExperimentChange.allCases.count - 1 {
                        Divider()
                    }
                }
            }
            if model.selected != nil, labeled < ExperimentRules.minimumLabeledDays {
                Text(ExperimentText.weakWeekBefore(have: labeled)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    private func marks(_ days: [ExperimentDay]) -> some View {
        HStack(spacing: 8) {
            ForEach(days) { day in
                VStack(spacing: 3) {
                    Image(systemName: symbol(day.mark))
                        .foregroundStyle(day.mark == .done ? Color.primary : (day.mark == .notDone ? Color.secondary : Color.secondary.opacity(0.6)))
                    Text("\(day.number)").font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Day \(day.number): \(words(day.mark))")
            }
        }
    }

    private func symbol(_ mark: ExperimentMark) -> String {
        switch mark {
        case .done: "checkmark.circle.fill"
        case .notDone: "xmark.circle"
        case .noData: "circle.dotted"
        }
    }

    private func words(_ mark: ExperimentMark) -> String {
        switch mark {
        case .done: ExperimentText.doneMark
        case .notDone: ExperimentText.notDoneMark
        case .noData: ExperimentText.noDataMark
        }
    }

    private func resultView(record: ExperimentRecord, result: ExperimentResult, days: [ExperimentDay]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TellsSectionLabel("Result")
            Text(record.change.title).font(.system(size: 14, weight: .semibold))
            chart(result)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text(ExperimentText.result(
                    target: model.target, difference: result.difference, low: result.low, high: result.high, extended: record.extended))
                    .font(.system(size: 12))
                Text(ExperimentText.didChange(result.daysDone, of: result.dayCount))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                if result.includesZero {
                    Text(ExperimentText.chance).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Two weekly means. The rule is the 95% range of the difference, placed on the mean of the week before.
    private func chart(_ result: ExperimentResult) -> some View {
        let beforeLabel = "Week before"
        let changeLabel = "Change week"
        return Chart {
            BarMark(x: .value("Week", beforeLabel), y: .value(model.target, result.beforeMean))
            BarMark(x: .value("Week", changeLabel), y: .value(model.target, result.changeMean))
            RuleMark(
                x: .value("Week", changeLabel),
                yStart: .value("Low", min(max(result.beforeMean + result.low, 0), 5)),
                yEnd: .value("High", min(max(result.beforeMean + result.high, 0), 5)))
                .lineStyle(StrokeStyle(lineWidth: 3))
        }
        .chartYScale(domain: 0...5)
        .frame(height: 140)
    }
}

/// Menu item 6 (design/experiences.md Section 8).
// DEFAULT: D-100
@MainActor
public final class ExperimentExperience: InsightExperience, StoredStateResetting {
    public let id = "experiment"
    public let displayName = ExperimentText.name
    public let glyph = "flask"
    public let menuOrder = 6

    private let storage: ExperimentStorage
    private var model: ExperimentModel?
    private var pendingChange: ExperimentChange?
    var currentModel: ExperimentModel? { model }
    var pending: ExperimentChange? { pendingChange }

    public init(defaults: UserDefaults = .standard) {
        storage = ExperimentStorage(defaults: defaults)
    }

    /// Deletes a record whose week before has left the store. The app calls it at start and at each closed window.
    public static func purgeStaleRecord(today: TellsDay, defaults: UserDefaults = .standard) {
        ExperimentStorage(defaults: defaults).purgeExpired(today: today)
    }

    /// Deletes the record. "Delete all data" calls it (SPEC.md 4.3).
    public static func clearStoredState(defaults: UserDefaults = .standard) {
        ExperimentStorage(defaults: defaults).clear()
    }

    /// The What-if "Test it" button gives its slider ID. The next view starts with the matching change selected (D-102).
    public func preselect(sliderID: String) {
        pendingChange = ExperimentChange(sliderID: sliderID)
    }

    /// This experience shows no model prediction, so it has no check-in gate (design/experiences.md 1.6).
    /// It needs no permission and no hardware.
    public func state(in context: InsightContext) async -> ExperienceState {
        storage.purgeExpired(today: context.today)
        let base: ExperienceState = context.model.isMock ? .practice : .ready
        guard let outcome = try? await ExperimentLoader.load(record: storage.record(), in: context) else { return base }
        if case .notEnough(_, let before, let change, _) = outcome {
            return .notEnoughData(have: min(before, change), need: ExperimentRules.minimumLabeledDays, unit: "days")
        }
        return base
    }

    public func makeView(in context: InsightContext) -> AnyView {
        model?.stop()
        let model = ExperimentModel(context: context, storage: storage, preselected: pendingChange)
        pendingChange = nil
        self.model = model
        model.start()
        return AnyView(ExperimentView(model: model))
    }

    /// Ends all Task work. The experience has no audio and no haptics. The window frees the view.
    public func stop() {
        model?.stop()
        model = nil
        pendingChange = nil
    }
}
