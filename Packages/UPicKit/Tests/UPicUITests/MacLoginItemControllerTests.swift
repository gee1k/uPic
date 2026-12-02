#if os(macOS)
import ServiceManagement
import XCTest
@testable import UPicUI

final class MacLoginItemControllerTests: XCTestCase {
    @MainActor func testRegistrationAndRemovalFollowSystemStatusWithoutStartupMutation() async {
        let service = LoginItemFixture()
        let controller = MacLoginItemController(service: service)
        XCTAssertEqual(service.registrations, 0)
        XCTAssertEqual(service.removals, 0)
        XCTAssertFalse(controller.isEnabled)

        await controller.setEnabled(true)
        XCTAssertEqual(service.registrations, 1)
        XCTAssertTrue(controller.isEnabled)
        await controller.setEnabled(true)
        XCTAssertEqual(service.registrations, 1)
        await controller.setEnabled(false)
        XCTAssertEqual(service.removals, 1)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNil(controller.errorMessage)
    }

    @MainActor func testPendingApprovalAndExternalRevocationNeverAppearEnabled() async {
        let service = LoginItemFixture()
        service.registrationStatus = .requiresApproval
        let controller = MacLoginItemController(service: service)
        await controller.setEnabled(true)
        XCTAssertEqual(service.registrations, 1)
        XCTAssertTrue(controller.requiresApproval)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNil(controller.errorMessage)
        await controller.setEnabled(true)
        XCTAssertEqual(service.registrations, 1, "Pending consent must not repeatedly register the service.")
        controller.openSystemSettings()
        XCTAssertEqual(service.settingsRequests, 1)

        service.status = .enabled
        controller.refresh()
        XCTAssertTrue(controller.isEnabled)
        service.status = .requiresApproval
        controller.refresh()
        XCTAssertFalse(controller.isEnabled)
        XCTAssertTrue(controller.requiresApproval)
        XCTAssertEqual(service.removals, 0)
    }

    @MainActor func testServiceFailuresPreserveActualEnabledState() async {
        let service = LoginItemFixture()
        service.registrationError = true
        let controller = MacLoginItemController(service: service)
        await controller.setEnabled(true)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNotNil(controller.errorMessage)

        service.status = .enabled
        controller.refresh()
        XCTAssertNil(controller.errorMessage)
        service.removalError = true
        await controller.setEnabled(false)
        XCTAssertTrue(controller.isEnabled, "A failed unregister must not claim login launch is off.")
        XCTAssertNotNil(controller.errorMessage)
        XCTAssertFalse(controller.changing)
    }

    @MainActor func testPendingRegistrationCanBeCancelledWithoutApprovingIt() async {
        let service = LoginItemFixture()
        service.status = .requiresApproval
        let controller = MacLoginItemController(service: service)
        XCTAssertFalse(controller.isEnabled)

        await controller.setEnabled(false)

        XCTAssertEqual(service.registrations, 0)
        XCTAssertEqual(service.removals, 1)
        XCTAssertEqual(controller.status, .notRegistered)
        XCTAssertFalse(controller.requiresApproval)
        XCTAssertNil(controller.errorMessage)
        await controller.setEnabled(false)
        XCTAssertEqual(service.removals, 1, "Already cancelled registrations must not be removed twice.")
    }

    @MainActor func testFailedPendingCancellationRetainsApprovalStateAndError() async {
        let service = LoginItemFixture()
        service.status = .requiresApproval
        service.removalError = true
        let controller = MacLoginItemController(service: service)

        await controller.setEnabled(false)

        XCTAssertEqual(service.removals, 1)
        XCTAssertTrue(controller.requiresApproval)
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNotNil(controller.errorMessage, "A failed cancellation must not be mistaken for a fresh approval request.")
        XCTAssertFalse(controller.changing)
        controller.refresh()
        XCTAssertNotNil(controller.errorMessage, "Returning from Settings without a status change must retain the error.")

        service.removalError = false
        await controller.setEnabled(false)
        XCTAssertEqual(service.removals, 2)
        XCTAssertEqual(controller.status, .notRegistered)
        XCTAssertNil(controller.errorMessage)
    }

    @MainActor func testUnavailableAndIsolatedEnvironmentsNeverRegister() async {
        let isolated = MacLoginItemController(service: nil)
        await isolated.setEnabled(true)
        isolated.openSystemSettings()
        isolated.refresh()
        XCTAssertFalse(isolated.isEnabled)
        XCTAssertFalse(isolated.canChange)
        XCTAssertTrue(isolated.unavailable)

        let service = LoginItemFixture()
        service.status = .notFound
        let unavailable = MacLoginItemController(service: service)
        await unavailable.setEnabled(true)
        XCTAssertEqual(service.registrations, 0)
        XCTAssertFalse(unavailable.canChange)
        XCTAssertTrue(unavailable.unavailable)
    }
}

@MainActor private final class LoginItemFixture: MacLoginItemService {
    var status: SMAppService.Status = .notRegistered
    var registrationStatus: SMAppService.Status = .enabled
    var registrationError = false
    var removalError = false
    var registrations = 0
    var removals = 0
    var settingsRequests = 0
    private struct FixtureError: Error {}

    func register() throws {
        registrations += 1
        if registrationError { throw FixtureError() }
        status = registrationStatus
    }
    func unregister() async throws {
        removals += 1
        if removalError { throw FixtureError() }
        status = .notRegistered
    }
    func openSystemSettings() { settingsRequests += 1 }
}
#endif
