import AppKit
import SwiftUI
import TellsCore

struct OnboardingView: View {
    let model: AppModel
    let onContinue: () -> Void
    @State private var showTroubleshooting = false

    private var primaryRow: PermissionRow? { model.permissionRows.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let row = primaryRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(for: row.status))
                        .font(.system(size: 15, weight: .semibold))
                    Text(row.sentence)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("STATUS")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(statusMessage(for: row.status))
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            if row.status != .granted {
                                Button("Check") { model.checkPermissionsNow() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }

                    Divider()

                    Text(PermissionInfo.sharedSentence)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

                Divider()

                HStack(spacing: 8) {
                    if row.status != .granted && !model.needsStart {
                        Button("Already switched on?") {
                            showTroubleshooting = true
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .popover(isPresented: $showTroubleshooting, arrowEdge: .bottom) {
                            troubleshootingPopover
                        }
                    }
                    Spacer()
                    if let buttonTitle = row.buttonTitle {
                        Button(buttonTitle) { model.performAction(for: row.kind) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                    }
                    if model.needsStart {
                        Button("Not now", action: onContinue)
                            .keyboardShortcut(.cancelAction)
                        Button("Start Collection") {
                            model.resume()
                            onContinue()
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("tells.onboarding.continue")
                    } else {
                        Button("Done", action: onContinue)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("tells.onboarding.continue")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
        }
        .frame(width: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { break }
                model.checkPermissionsNow()
            }
        }
    }

    private var troubleshootingPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Refresh stale permission")
                .font(.system(size: 12, weight: .semibold))
            Text("1. Open Input Monitoring in System Settings.\n2. Select Tells and click - to remove the older entry.\n3. Click Reveal App below and add this copy with +.\n4. Quit and reopen Tells so macOS applies the grant.")
                .font(.system(size: 11))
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
        case .granted: "Input Monitoring allowed"
        case .denied: "Enable Input Monitoring"
        case .notAsked: "Allow Input Monitoring"
        }
    }

    private func statusMessage(for status: PermissionStatus) -> String {
        switch status {
        case .granted: "Keyboard access granted"
        case .denied: "Permission needed in System Settings"
        case .notAsked: "Waiting for permission"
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
