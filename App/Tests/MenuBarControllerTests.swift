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

    @Test func openAndCloseFreesHostingControllerAtIdle() async throws {
        let (menu, _) = controller()
        #expect(!menu.hasPopoverContent)
        menu.openPopover()
        #expect(menu.hasPopoverContent)
        menu.closePopover()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!menu.hasPopoverContent)
    }

    @Test func resetPositionShowsSproutAndRestoresItEvenWhenAlreadyVisible() {
        let model = AppModel()
        var resets = 0
        model.onResetCompanionPosition = {
            #expect(model.isCompanionVisible)
            resets += 1
        }
        #expect(!model.isCompanionVisible)
        model.resetCompanionPosition()
        model.resetCompanionPosition()
        #expect(resets == 2)
        #expect(model.isCompanionVisible)
    }

    @Test func statusSummaryReflectsPermissionsAndPause() {
        let (menu, model) = controller()
        model.store = InMemoryFeatureStore()
        #expect(menu.statusSummaryTitle == "No active sensors")
        #expect(menu.statusButtonTitle == " !")
        #expect(menu.statusToolTip == "Tells — No active sensors")

        model.pauseUntilResumed()
        #expect(menu.statusSummaryTitle == "Paused")
        #expect(menu.statusButtonTitle == " Paused")
        #expect(menu.statusToolTip == "Tells — Paused")

        model.resume()
        #expect(menu.statusSummaryTitle == "No active sensors")
        #expect(menu.statusButtonTitle == " !")
    }

    @Test func grantedPermissionCannotHideUnavailableStore() {
        final class GrantedPermissions: PermissionChecking, @unchecked Sendable {
            func status(of kind: PermissionKind) -> PermissionStatus { .granted }
            func request(_ kind: PermissionKind) {}
        }
        let model = AppModel(permissions: GrantedPermissions())
        let (menu, _) = controller(model)
        model.startupFailure = "Store unavailable"
        #expect(menu.statusSummaryTitle == "Storage unavailable")
        #expect(menu.statusButtonTitle == " !")
        #expect(menu.statusToolTip == "Tells — Storage unavailable")
    }

    @Test func trackedSummaryShowsMinutesOnlyWhenStorePresent() {
        let (noStoreMenu, _) = controller()
        #expect(noStoreMenu.trackedSummaryText == nil)

        let model = AppModel()
        model.store = InMemoryFeatureStore()
        let (storeMenu, _) = controller(model)
        #expect(storeMenu.trackedSummaryText == "Starting today")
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

        menu.confirmAndDeleteAllData()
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

        menu.confirmAndDeleteAllData()
        try await Task.sleep(for: .milliseconds(25))

        #expect(alerts == ["Delete all data?"])
        #expect(await store.deleteCount == 0)
    }
}
