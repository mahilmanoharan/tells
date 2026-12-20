import SwiftUI

/// Visual metadata and shared macOS Liquid Glass surfaces for `CompanionUI`.
enum TellsExperienceTheme {
    static func accent(for id: String) -> Color {
        switch id {
        case "youVsMac": .indigo
        case "typingSound": .cyan
        case "ghostRacer": .mint
        case "whatIf": .purple
        case "hapticWeek": .orange
        case "experiment": .teal
        case "nudge": .pink
        default: .accentColor
        }
    }

    static func shortLabel(for id: String, fallback: String) -> String {
        switch id {
        case "youVsMac": "You vs Mac"
        case "typingSound": "Rhythm"
        case "ghostRacer": "Ghost Racer"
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
        case "ghostRacer": "Race your reference pace"
        case "whatIf": "Explore how shifts predict energy"
        case "hapticWeek": "Feel your past week"
        case "experiment": "Test one routine change"
        case "nudge": "Drift alerts and quiet hours"
        default: ""
        }
    }
}

/// Soft ambient backdrop so Liquid Glass cards have depth inside fixed-size windows.
struct TellsAmbientBackground: View {
    let tint: Color

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                colors: [
                    tint.opacity(0.16),
                    Color.clear,
                    tint.opacity(0.08),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [tint.opacity(0.18), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 280
            )
        }
        .ignoresSafeArea()
    }
}

/// Rounded Liquid Glass card container used across Check-in and Insight experiences.
struct TellsGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var padding: CGFloat = 14
    var tint: Color?

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .glassEffect(
                tint.map { .regular.tint($0.opacity(0.18)) } ?? .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
    }
}

extension View {
    func tellsGlassCard(cornerRadius: CGFloat = 14, padding: CGFloat = 14, tint: Color? = nil) -> some View {
        modifier(TellsGlassCardModifier(cornerRadius: cornerRadius, padding: padding, tint: tint))
    }
}

/// Consistent app-style header bar for Check-in and each Insight experience.
struct TellsExperienceHeader: View {
    let glyph: String
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.9), tint.opacity(0.62)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 40, height: 40)
                    .shadow(color: tint.opacity(0.28), radius: 6, y: 2)
                Image(systemName: glyph)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Compact pill banner shown when `MockModelProvider` is active.
struct TellsPracticeBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.indigo)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular.tint(Color.indigo.opacity(0.14)), in: Capsule())
    }
}

/// Tactile 1–5 pill selector shared by Check-in and You vs. your Mac.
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
                        .foregroundStyle(isSelected ? .white : .primary)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [tint, tint.opacity(0.82)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .shadow(color: tint.opacity(0.32), radius: 5, y: 2)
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
