import AppKit
import SwiftUI
import TellsCore

struct OnboardingView: View {
    let model: AppModel
    let onContinue: () -> Void
    @State private var showTroubleshooting = false

    private var primaryRow: PermissionRow? { model.permissionRows.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let row = primaryRow {
                heroSection(row)
                statusPill(row)
                actionSection(row)
            }

            Divider()

            Text(PermissionInfo.sharedSentence)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 400)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { break }
                model.checkPermissionsNow()
            }
        }
    }

    private func heroSection(_ row: PermissionRow) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(statusColor(for: row.status).opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: row.status == .granted ? "checkmark.shield.fill" : "keyboard.badge.ellipsis")
                    .font(.title2)
                    .foregroundStyle(statusColor(for: row.status))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(headline(for: row.status))
                    .font(.title3.bold())
                Text(row.sentence)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func statusPill(_ row: PermissionRow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.symbolName)
                .foregroundStyle(statusColor(for: row.status))
            Text(statusMessage(for: row.status))
                .font(.subheadline.weight(.medium))
            Spacer()
            if row.status != .granted {
                Button("Check") { model.checkPermissionsNow() }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(statusColor(for: row.status).opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func actionSection(_ row: PermissionRow) -> some View {
        if let buttonTitle = row.buttonTitle {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button(buttonTitle) { model.performAction(for: row.kind) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                    Spacer()

                    Button("Done", action: onContinue)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("tells.onboarding.continue")
                }

                Button("Already switched on in System Settings?") {
                    showTroubleshooting = true
                }
                .buttonStyle(.link)
                .font(.caption)
                .popover(isPresented: $showTroubleshooting, arrowEdge: .bottom) {
                    troubleshootingPopover
                }
            }
        } else {
            HStack {
                Spacer()
                Button("Done", action: onContinue)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("tells.onboarding.continue")
            }
        }
    }

    private var troubleshootingPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Refresh stale permission")
                .font(.subheadline.bold())
            Text("1. Open Input Monitoring in System Settings.\n2. Select Tells and click - to remove the older entry.\n3. Click Reveal App below and add this copy with +.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Reveal App") { model.revealApp() }
                    .buttonStyle(.bordered)
                Button("Check Again") { model.checkPermissionsNow() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 280)
    }

    private func headline(for status: PermissionStatus) -> String {
        switch status {
        case .granted: "Input Monitoring active"
        case .denied: "Enable Input Monitoring"
        case .notAsked: "Allow Input Monitoring"
        }
    }

    private func statusMessage(for status: PermissionStatus) -> String {
        switch status {
        case .granted: "Typing rhythm is recording"
        case .denied: "Permission needed in System Settings"
        case .notAsked: "Waiting for permission"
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
