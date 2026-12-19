import AppKit
import CompanionUI
import SwiftUI

/// The menu bar item and transient SwiftUI popover.
/// Zero hosting view stays allocated while the popover is closed (D-086, D-096).
// DEFAULT: D-086
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let presentAlert: @MainActor (NSAlert) -> NSApplication.ModalResponse

    /// `installStatusItem` is false in tests, so they do not add an item to the real menu bar.
    init(
        model: AppModel,
        installStatusItem: Bool = true,
        presentAlert: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    ) {
        self.model = model
        self.presentAlert = presentAlert
        statusItem = installStatusItem ? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) : nil
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        if let button = statusItem?.button {
            button.target = self
            button.action = #selector(handleStatusClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        model.onStatusChange = { [weak self] in self?.refreshStatusIndicator() }
        refreshStatusIndicator()
    }

    var isPopoverShown: Bool { popover.isShown }
    var hasPopoverContent: Bool { popover.contentViewController != nil }

    var statusSummaryTitle: String {
        if model.isPaused { return "Paused" }
        if model.keyboardAvailability == .available { return "Recording" }
        return "Input Monitoring needed"
    }

    var statusButtonTitle: String {
        if model.isPaused { return " Paused" }
        if model.keyboardAvailability != .available { return " !" }
        return ""
    }

    var statusToolTip: String {
        if model.isPaused { return "Tells — Paused" }
        if model.keyboardAvailability == .available { return "Tells — Recording" }
        return "Tells — Input Monitoring needed"
    }

    var trackedSummaryText: String? {
        guard model.store != nil else { return nil }
        let minutes = model.todayWindowCount * 5
        return minutes > 0 ? "\(minutes)m tracked today" : "Starting today"
    }

    func refreshStatusIndicator() {
        guard let button = statusItem?.button else { return }
        button.image = NSImage(systemSymbolName: "leaf", accessibilityDescription: statusToolTip)
        button.imagePosition = .imageLeading
        button.title = statusButtonTitle
        button.appearsDisabled = model.isPaused
        button.toolTip = statusToolTip
    }

    @objc private func handleStatusClick(_ sender: AnyObject?) {
        togglePopover()
    }

    func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    func openPopover() {
        model.checkPermissionsNow()
        let content = MenuBarPopoverView(
            model: model,
            controller: self
        )
        let hosting = NSHostingController(rootView: content)
        let size = hosting.view.fittingSize
        hosting.sizingOptions = []
        popover.contentSize = size
        popover.contentViewController = hosting
        if let button = statusItem?.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func closePopover() {
        popover.performClose(nil)
        scheduleHostingRelease()
    }

    func popoverDidClose(_ notification: Notification) {
        scheduleHostingRelease()
    }

    private func scheduleHostingRelease() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.popover.isShown else { return }
            self.popover.contentViewController = nil
        }
    }

    /// One confirmation, then `deleteAllData()`.
    // DEFAULT: D-073
    func confirmAndDeleteAllData() {
        closePopover()
        let alert = NSAlert()
        alert.messageText = "Delete all data?"
        alert.informativeText = "Tells deletes all saved features, daily summaries and check-ins. This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete All Data")
        alert.addButton(withTitle: "Cancel")
        guard presentAlert(alert) == .alertFirstButtonReturn else { return }
        let model = model
        let presentAlert = presentAlert
        Task {
            do {
                try await model.deleteAllData()
            } catch {
                let errorAlert = NSAlert()
                errorAlert.alertStyle = .warning
                errorAlert.messageText = "Delete failed: \(error.localizedDescription)"
                _ = presentAlert(errorAlert)
            }
        }
    }

    /// Folder panel, then `exportGateCSV(to:)`, then one result alert.
    // DEFAULT: D-078
    func chooseFolderAndExport() {
        closePopover()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let model = model
        let presentAlert = presentAlert
        Task {
            let alert = NSAlert()
            alert.messageText = await model.exportGateCSV(to: folder)
            _ = presentAlert(alert)
        }
    }
}

private struct MenuBarPopoverView: View {
    let model: AppModel
    unowned let controller: MenuBarController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusHeader

            if let failure = model.startupFailure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }

            sproutCard

            VStack(spacing: 8) {
                Button {
                    controller.closePopover()
                    model.showCheckIn()
                } label: {
                    HStack {
                        Image(systemName: "square.and.pencil")
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Daily Check-in").font(.subheadline.weight(.medium))
                            Text("Rate energy, mood, and social (1-5)").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.18)))
                .disabled(!model.canCheckIn)
                .opacity(model.canCheckIn ? 1 : 0.5)

                pauseControls
            }

            Divider()

            footerRow
        }
        .padding(14)
        .frame(width: 300)
    }

    @ViewBuilder
    private var statusHeader: some View {
        if model.isPaused {
            HStack(spacing: 10) {
                Image(systemName: "pause.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recording paused").font(.subheadline.weight(.semibold))
                    Text("Resume to keep tracking today").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Resume") { model.resume() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(10)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        } else if model.keyboardAvailability != .available {
            Button {
                controller.closePopover()
                model.showOnboarding()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Turn on Input Monitoring").font(.subheadline.weight(.semibold))
                        Text("Needed to measure typing rhythm").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35)))
        } else {
            HStack(spacing: 8) {
                Circle().fill(Color.green).frame(width: 8, height: 8)
                Text("Recording").font(.subheadline.weight(.semibold))
                Spacer()
                if let summary = controller.trackedSummaryText {
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var sproutCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { model.isCompanionVisible },
                set: { model.isCompanionVisible = $0 }
            )) {
                HStack(spacing: 8) {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sprout on Desktop").font(.subheadline.weight(.medium))
                        Text(model.isCompanionVisible
                             ? "Click Sprout on screen for insights"
                             : "Hidden from desktop")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)

            HStack {
                Text("Size")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Size", selection: Binding(
                    get: { model.companionSize },
                    set: { model.setCompanionSize($0) }
                )) {
                    ForEach(CompanionSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 175)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.18)))
    }

    private var pauseControls: some View {
        HStack(spacing: 6) {
            Label("Pause", systemImage: "pause.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("1 hr") { model.pause(for: 3600) }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("Today") { model.pauseUntilTomorrow() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("Until resumed") { model.pauseUntilResumed() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.18)))
    }

    private var footerRow: some View {
        HStack(spacing: 12) {
            Button {
                controller.closePopover()
                model.showOnboarding()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(model.keyboardAvailability == .available ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text("Permissions")
                }
                .font(.caption)
            }
            .buttonStyle(.plain)

            Menu("Data") {
                Button("Export CSV…") { controller.chooseFolderAndExport() }
                    .disabled(!model.canExport)
                Divider()
                Button("Delete All Data…", role: .destructive) { controller.confirmAndDeleteAllData() }
            }
            .menuStyle(.borderlessButton)
            .font(.caption)
            .fixedSize()

            Spacer()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
