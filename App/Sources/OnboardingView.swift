import AppKit
import SwiftUI
import TellsCore

struct OnboardingView: View {
    let model: AppModel
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Permissions & Live Status").font(.title2.bold())
                Text("Check what Tells can access and what is recording on your Mac right now.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ForEach(model.permissionRows) { row in
                permissionCard(row)
            }

            sensorStatusCard

            Text(PermissionInfo.sharedSentence)
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack {
                Button("Check Again") { model.checkPermissionsNow() }
                    .accessibilityIdentifier("tells.onboarding.checkAgain")
                Spacer()
                Button("Continue", action: onContinue)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("tells.onboarding.continue")
            }
        }
        .padding(20)
        .frame(width: 470)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { break }
                model.checkPermissionsNow()
            }
        }
    }

    private func permissionCard(_ row: PermissionRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: row.symbolName)
                    .foregroundStyle(statusColor(for: row.status))
                Text(row.title).font(.headline)
                Spacer()
                Text(row.badgeText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor(for: row.status))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusColor(for: row.status).opacity(0.14), in: Capsule())
            }

            Text(row.sentence)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let title = row.buttonTitle {
                HStack(spacing: 8) {
                    Button(title) { model.performAction(for: row.kind) }
                        .buttonStyle(.borderedProminent)
                    Button("Reveal Tells.app") { model.revealApp() }
                }

                Text(
                    "Already switched on in System Settings? Rebuilt builds get a new signature. " +
                    "Select Tells in Input Monitoring, click - to remove the old entry, " +
                    "add this build with + (or drag from Reveal Tells.app), then click Check Again."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("Permission is active. Keyboard timing updates automatically while Tells runs.")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2)))
    }

    private var sensorStatusCard: some View {
        let keyboardActive = !model.isPaused && model.keyboardAvailability == .available
        let passiveActive = !model.isPaused
        return VStack(alignment: .leading, spacing: 8) {
            Text("Recording right now").font(.subheadline.weight(.semibold))
            sensorLine(
                name: "Typing rhythm (Keyboard)",
                detail: model.isPaused ? "Paused"
                    : (model.keyboardAvailability == .available ? "Recording" : "Paused — needs Input Monitoring"),
                active: keyboardActive
            )
            sensorLine(
                name: "Mac activity & timing",
                detail: passiveActive ? "Recording (no permission needed)" : "Paused",
                active: passiveActive
            )
            sensorLine(
                name: "App categories (no app names)",
                detail: passiveActive ? "Recording (no permission needed)" : "Paused",
                active: passiveActive
            )
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2)))
    }

    private func sensorLine(name: String, detail: String, active: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: active ? "checkmark.circle.fill" : "pause.circle.fill")
                .font(.caption)
                .foregroundStyle(active ? Color.green : Color.orange)
            Text(name).font(.caption.weight(.medium))
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func statusColor(for status: PermissionStatus) -> Color {
        switch status {
        case .granted: .green
        case .denied: .orange
        case .notAsked: .blue
        }
    }
}

/// Opens the onboarding window and refreshes the status when the app becomes active.
@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private var activeObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [model] _ in
            MainActor.assumeIsolated { model.checkPermissionsNow() }
        }
    }

    func show() {
        model.checkPermissionsNow()
        window?.close()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        let newWindow = makeFixedSizeWindow(
            title: "Tells Permissions",
            content: OnboardingView(model: model) { [weak self] in self?.window?.close() }
        )
        window = newWindow
        // D-096: release the hosting view after close so no view task stays alive at idle.
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: newWindow, queue: .main
        ) { [weak self, weak newWindow] _ in
            MainActor.assumeIsolated {
                guard let self, let newWindow else { return }
                releaseHostingContentAfterClose(of: newWindow) { [weak self] in
                    guard let self, self.window === newWindow else { return }
                    if let observer = self.closeObserver { NotificationCenter.default.removeObserver(observer) }
                    self.closeObserver = nil
                    self.window = nil
                }
            }
        }
        NSApplication.shared.activate()
        newWindow.makeKeyAndOrderFront(nil)
    }
}
