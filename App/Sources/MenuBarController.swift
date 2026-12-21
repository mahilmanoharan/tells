import AppKit
import CompanionUI
import SwiftUI
import TellsCore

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

    private var recordingKeyboard: Bool {
        model.activeSensors.contains(.keyboard) && model.keyboardAvailability == .available
    }

    var statusSummaryTitle: String {
        if model.store == nil { return "Storage unavailable" }
        if model.needsStart { return "Collection off" }
        if model.isPaused { return "Paused" }
        if model.collectionFailure != nil { return "Storage error" }
        if model.activeSensors.isEmpty { return "No active sensors" }
        return recordingKeyboard ? "Recording" : "Typing off"
    }

    var sensorSummary: String {
        var names = [String]()
        if model.activeSensors.contains(.activity) { names.append("Mac activity") }
        if model.activeSensors.contains(.appswitch) { names.append("app categories") }
        if recordingKeyboard { names.append("typing times") }
        return names.isEmpty ? "No active sensors" : names.joined(separator: ", ")
    }

    var statusButtonTitle: String {
        if model.store == nil || model.collectionFailure != nil { return " !" }
        if model.needsStart { return " Off" }
        if model.isPaused { return " Paused" }
        return recordingKeyboard ? "" : " !"
    }

    var statusToolTip: String { "Tells — \(statusSummaryTitle)" }

    var trackedSummaryText: String? {
        guard model.store != nil else { return nil }
        let minutes = Int(model.trackedSeconds / 60)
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
        alert.informativeText = "Tells deletes saved data and closes open forms. Exported files stay in their folders. You cannot undo this."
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
        panel.message = "These files contain activity times and check-in scores. Choose a private folder that does not sync."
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
        VStack(alignment: .leading, spacing: 0) {
            statusHeader
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            if let failure = model.startupFailure ?? model.collectionFailure {
                Divider()
                Text(failure)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }

            Divider()

            sproutSection
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            Button {
                controller.closePopover()
                model.showCheckIn()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Daily Check-in").font(.system(size: 12, weight: .medium))
                        Text("Rate energy, mood, and social (1-5)").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canCheckIn)
            .opacity(model.canCheckIn ? 1 : 0.45)

            Divider()

            pauseControls
                .disabled(model.needsStart || model.store == nil)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)

            Divider()

            footerRow
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
        }
        .frame(width: 292)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var statusHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(controller.statusSummaryTitle).font(.system(size: 12, weight: .semibold))
                if model.store != nil && !model.isPaused {
                    Text(controller.sensorSummary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let summary = controller.trackedSummaryText {
                        Text(summary)
                    }
                    if let end = model.lastSavedEnd {
                        Text("Last saved period ended at \(end.formatted(date: .omitted, time: .shortened))")
                    }
                }
            }
            .font(.system(size: 11))
            Spacer()
            if model.needsStart {
                Button("Set up…") {
                    controller.closePopover()
                    model.showOnboarding()
                }
            } else if model.isPaused {
                Button("Resume") { model.resume() }
                    .buttonStyle(.borderedProminent)
            } else if model.store != nil && model.keyboardAvailability != .available {
                Button("Permissions…") {
                    controller.closePopover()
                    model.showOnboarding()
                }
            }
        }
        .controlSize(.small)
    }

    private var sproutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { model.isCompanionVisible },
                set: { model.isCompanionVisible = $0 }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sprout on Desktop").font(.system(size: 12, weight: .medium))
                    Text(model.isCompanionVisible
                         ? "Click Sprout on screen for insights"
                         : "Hidden from desktop")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack {
                Text("SIZE")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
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
                .controlSize(.small)
                .frame(width: 175)
            }

            Button("Reset Position") {
                controller.closePopover()
                model.resetCompanionPosition()
            }
            .controlSize(.small)
            .help("Show Sprout at the lower-right corner of the main display.")
        }
    }

    private var pauseControls: some View {
        HStack(spacing: 6) {
            Text("PAUSE")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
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
    }

    private var footerRow: some View {
        HStack(spacing: 12) {
            Button {
                controller.closePopover()
                model.showOnboarding()
            } label: {
                Text("Permissions")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)

            Menu("Data") {
                Button("Export CSV…") { controller.chooseFolderAndExport() }
                    .disabled(!model.canExport)
                Divider()
                Button("Delete All Data…", role: .destructive) { controller.confirmAndDeleteAllData() }
            }
            .menuStyle(.borderlessButton)
            .font(.system(size: 11))
            .fixedSize()

            Spacer()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}
