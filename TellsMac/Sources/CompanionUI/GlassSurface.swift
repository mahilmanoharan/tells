import SwiftUI

/// Visual metadata and shared system-default panel layout primitives for `CompanionUI`.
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

/// Clean system-default window background with no colored washes.
struct TellsAmbientBackground: View {
    let tint: Color

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .ignoresSafeArea()
    }
}

/// Minimal open section modifier keeping IDE-style vertical spacing without nested borders.
struct TellsGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 10
    var padding: CGFloat = 12
    var tint: Color?

    func body(content: Content) -> some View {
        content
            .padding(.vertical, max(2, padding - 8))
    }
}

extension View {
    func tellsGlassCard(cornerRadius: CGFloat = 10, padding: CGFloat = 12, tint: Color? = nil) -> some View {
        modifier(TellsGlassCardModifier(cornerRadius: cornerRadius, padding: padding, tint: tint))
    }
}

/// Subtle uppercase section label matching IDE sidebar/inspector headers.
struct TellsSectionLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
    }
}

/// Clean IDE-style top header bar separated by a full-width hairline divider.
struct TellsExperienceHeader: View {
    let glyph: String
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 10)
            Divider()
        }
    }
}

/// Quiet inline status note shown when `MockModelProvider` is active.
struct TellsPracticeBadge: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

/// Crisp neutral 1–5 segmented-style selector matching system IDE controls.
struct TellsScalePicker: View {
    let selected: Int?
    let tint: Color
    let accessibilityPrefix: String
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(CheckInModel.scale), id: \.self) { value in
                let isSelected = selected == value
                Button {
                    onSelect(value)
                } label: {
                    Text("\(value)")
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .foregroundStyle(isSelected ? Color(nsColor: .windowBackgroundColor) : .primary)
                        .background {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? Color.primary : Color(nsColor: .controlBackgroundColor))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: isSelected ? 0 : 0.75)
                                )
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(accessibilityPrefix) \(value)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}
