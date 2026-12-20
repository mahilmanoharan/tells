import SwiftUI

/// Visual metadata and shared neutral macOS Liquid Glass surfaces for `CompanionUI`.
enum TellsExperienceTheme {
    static func accent(for id: String) -> Color {
        .primary
    }

    static func shortLabel(for id: String, fallback: String) -> String {
        switch id {
        case "youVsMac": "You vs Mac"
        case "typingSound": "Rhythm"
        case "ghostRacer": "Pace Test"
        case "whatIf": "What-if"
        case "hapticWeek": "Haptic Week"
        case "experiment": "Experiment"
        case "nudge": "Nudge"
        default: fallback
        }
    }

    static func subtitle(for id: String) -> String {
        switch id {
        case "youVsMac": "Compare your daily guess"
        case "typingSound": "Listen to your typing flow"
        case "ghostRacer": "Type a sentence against your usual pace"
        case "whatIf": "Explore how shifts predict energy"
        case "hapticWeek": "Spot and feel your lower-score days"
        case "experiment": "Compare 7 days of a habit vs. last week"
        case "nudge": "Drift alerts and quiet hours"
        default: ""
        }
    }
}

/// Clean neutral frosted backdrop with no colored backlighting.
struct TellsAmbientBackground: View {
    let tint: Color

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .ignoresSafeArea()
    }
}

/// Rounded neutral Liquid Glass card container used across Check-in and Insight experiences.
struct TellsGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 14
    var tint: Color?

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    func tellsGlassCard(cornerRadius: CGFloat = 14, padding: CGFloat = 14, tint: Color? = nil) -> some View {
        modifier(TellsGlassCardModifier(cornerRadius: cornerRadius, padding: padding, tint: tint))
    }
}

/// Clean typographic header bar for Check-in and each Insight experience.
struct TellsExperienceHeader: View {
    let glyph: String
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.title3.weight(.bold))
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Compact neutral pill banner shown when `MockModelProvider` is active.
struct TellsPracticeBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: Capsule())
    }
}

/// Tactile neutral 1–5 pill selector shared by Check-in and You vs. your Mac.
struct TellsScalePicker: View {
    let selected: Int?
    let tint: Color
    let accessibilityPrefix: String
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(CheckInModel.scale), id: \.self) { value in
                let isSelected = selected == value
                Button {
                    onSelect(value)
                } label: {
                    Text("\(value)")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .foregroundStyle(isSelected ? Color(nsColor: .windowBackgroundColor) : .primary)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                                    )
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .scaleEffect(isSelected ? 1.03 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.76), value: isSelected)
                .accessibilityLabel("\(accessibilityPrefix) \(value)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}
