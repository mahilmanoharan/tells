import AppKit
import CompanionUI
import Foundation
import MacSensors
import Testing
import TellsCore
@testable import Tells

@MainActor
struct MenuBarControllerTests {
    private func controller(
        _ model: AppModel = AppModel(),
        presentAlert: @escaping @MainActor (NSAlert) -> NSApplication.ModalResponse = { _ in .alertSecondButtonReturn }
    ) -> (MenuBarController, AppModel) {
        (MenuBarController(model: model, installStatusItem: false, presentAlert: presentAlert), model)
    }

    @Test func defaultMenuHasAllItems() {
        let (menu, _) = controller()
        #expect(menu.itemTitles == [
            "Status: Needs Input Monitoring", "-",
            "Show Companion", "Companion Size", "Check in", "Pause Tells", "Permissions…",
            "Export CSV for Gate…", "Delete All Data…", "-", "Quit Tells",
        ])
        #expect(menu.item(titled: "Companion Size")?.submenu?.items.map(\.title) == ["Small", "Medium", "Large"])
        #expect(menu.item(titled: "Pause Tells")?.submenu?.items.map(\.title) == ["For 1 Hour", "Until Tomorrow", "Until Resumed"])
    }

    @Test func companionTitleFollowsVisibility() {
        let (menu, model) = controller()
        model.isCompanionVisible = true
        menu.rebuild()
        #expect(menu.itemTitles[2] == "Hide Companion")
    }

    @Test func storeNilDisablesCheckInAndExport() {
        let (menu, _) = controller()
        #expect(menu.item(titled: "Check in")?.isEnabled == false)
        #expect(menu.item(titled: "Export CSV for Gate…")?.isEnabled == false)
        #expect(menu.item(titled: "Delete All Data…")?.isEnabled == true)
    }

    @Test func storeSetEnablesCheckInAndExportAndShowsWindowCount() {
        let model = AppModel()
        model.store = InMemoryFeatureStore()
        let (menu, _) = controller(model)
        #expect(menu.item(titled: "Check in")?.isEnabled == true)
        #expect(menu.item(titled: "Export CSV for Gate…")?.isEnabled == true)
        #expect(menu.itemTitles.contains("Today: 0 windows saved"))
    }

    @Test func pausedMenuShowsResumeAndPausedStatus() {
        let (menu, model) = controller()
        model.pauseUntilResumed()
        menu.rebuild()
        #expect(menu.itemTitles.contains("Resume Tells"))
        #expect(menu.statusSummaryTitle == "Status: Paused — resume to record")
        #expect(menu.statusButtonTitle == " Paused")
        model.resume()
        menu.rebuild()
        #expect(!menu.itemTitles.contains("Resume Tells"))
        #expect(menu.statusSummaryTitle == "Status: Needs Input Monitoring")
        #expect(menu.statusButtonTitle == " !")
    }

    @Test func grantedPermissionShowsActiveStatusIndicator() {
        final class GrantedPermissions: PermissionChecking, @unchecked Sendable {
            func status(of kind: PermissionKind) -> PermissionStatus { .granted }
            func request(_ kind: PermissionKind) {}
        }
        let model = AppModel(permissions: GrantedPermissions())
        let (menu, _) = controller(model)
        #expect(menu.statusSummaryTitle == "Status: Recording active")
        #expect(menu.statusButtonTitle == "")
        #expect(menu.statusToolTip == "Tells — Recording active")
    }

    @Test func startupFailureShowsDisabledLineAndSeparator() {
        let model = AppModel()
        model.startupFailure = "Tells could not open its store: x"
        let (menu, _) = controller(model)
        let line = menu.item(titled: "Tells could not open its store: x")
        #expect(line?.isEnabled == false)
        #expect(menu.itemTitles[3] == "Tells could not open its store: x")
        #expect(menu.itemTitles[4] == "-")
    }

    @Test func itemActionCallsModel() {
        let (menu, model) = controller()
        let item = menu.item(titled: "Show Companion")
        _ = item?.target?.perform(item?.action)
        #expect(model.isCompanionVisible == true)
    }

    @Test func companionSizeSubmenuUpdatesModelAndCheckmark() {
        let (menu, model) = controller()
        let submenu = menu.item(titled: "Companion Size")?.submenu
        #expect(submenu?.item(withTitle: "Medium")?.state == .on)
        let large = submenu?.item(withTitle: "Large")
        _ = large?.target?.perform(large?.action)
        #expect(model.companionSize == .large)
        menu.rebuild()
        #expect(menu.item(titled: "Companion Size")?.submenu?.item(withTitle: "Large")?.state == .on)
    }

    @Test func deleteAllDataFailurePresentsErrorAlert() async throws {
        struct DeleteFailure: LocalizedError {
            var errorDescription: String? { "disk is read-only" }
        }
        actor FailingDeleteStore: FeatureStore {
            func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] { [] }
            func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { [] }
            func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] { [] }
            func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { [] }
            func save(_ row: FeatureRow) async throws {}
            func save(_ row: DailyRow) async throws {}
            func save(_ summary: DailySummary) async throws {}
            func save(_ checkIn: CheckIn) async throws {}
            func deleteExpired(today: TellsDay) async throws {}
            func deleteAll() async throws { throw DeleteFailure() }
        }

        let model = AppModel()
        model.store = FailingDeleteStore()
        var alerts: [(message: String, style: NSAlert.Style)] = []
        let (menu, _) = controller(model) { alert in
            alerts.append((alert.messageText, alert.alertStyle))
            return .alertFirstButtonReturn
        }

        let item = try #require(menu.item(titled: "Delete All Data…"))
        _ = item.target?.perform(item.action)
        for _ in 0..<400 where alerts.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(alerts.count == 2)
        #expect(alerts[0].message == "Delete all data?")
        #expect(alerts[1].message == "Delete failed: disk is read-only")
        #expect(alerts[1].style == .warning)
    }

    @Test func deleteAllDataCancelDoesNotDeleteOrPresentErrorAlert() async throws {
        actor TrackingStore: FeatureStore {
            private(set) var deleteCount = 0
            func featureRows(_ sensor: SensorID?, in interval: DateInterval) async throws -> [FeatureRow] { [] }
            func dailyRows(_ days: ClosedRange<TellsDay>) async throws -> [DailyRow] { [] }
            func dailySummaries(_ days: ClosedRange<TellsDay>) async throws -> [DailySummary] { [] }
            func checkIns(_ days: ClosedRange<TellsDay>) async throws -> [CheckIn] { [] }
            func save(_ row: FeatureRow) async throws {}
            func save(_ row: DailyRow) async throws {}
            func save(_ summary: DailySummary) async throws {}
            func save(_ checkIn: CheckIn) async throws {}
            func deleteExpired(today: TellsDay) async throws {}
            func deleteAll() async throws { deleteCount += 1 }
        }

        let model = AppModel()
        let store = TrackingStore()
        model.store = store
        var alerts: [String] = []
        let (menu, _) = controller(model) { alert in
            alerts.append(alert.messageText)
            return .alertSecondButtonReturn
        }

        let item = try #require(menu.item(titled: "Delete All Data…"))
        _ = item.target?.perform(item.action)
        try await Task.sleep(for: .milliseconds(25))

        #expect(alerts == ["Delete all data?"])
        #expect(await store.deleteCount == 0)
    }
}
