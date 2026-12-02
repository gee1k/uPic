import UPicLocalization
#if os(macOS)
import Foundation
import Observation
import ServiceManagement

@MainActor protocol MacLoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
    func openSystemSettings()
}

@MainActor private struct SystemLoginItemService: MacLoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() async throws { try await SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// ServiceManagement is the source of truth. No separate preference claims
/// that login launch is enabled when macOS has denied or revoked approval.
/// https://developer.apple.com/documentation/servicemanagement/smappservice
@MainActor @Observable final class MacLoginItemController {
    static let shared: MacLoginItemController = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["UPIC_TEST_STORAGE_NAME"] != nil
            || environment["UPIC_TEST_DATA_DIR"] != nil
            || environment["UPIC_LIVE_ICLOUD_TEST"] != nil
            || environment["XCTestConfigurationFilePath"] != nil {
            return MacLoginItemController(service: nil)
        }
        #endif
        return MacLoginItemController(service: SystemLoginItemService())
    }()

    private(set) var status: SMAppService.Status
    private(set) var changing = false
    private(set) var errorMessage: String?
    @ObservationIgnored private let service: (any MacLoginItemService)?

    init(service: (any MacLoginItemService)?) {
        self.service = service
        status = service?.status ?? .notRegistered
    }

    var isEnabled: Bool { status == .enabled }
    var requiresApproval: Bool { status == .requiresApproval }
    var canChange: Bool { service != nil && status != .notFound && !changing }
    var unavailable: Bool { service == nil || status == .notFound }

    func refresh() {
        let latest = service?.status ?? .notRegistered
        if status != latest { errorMessage = nil }
        status = latest
    }

    func setEnabled(_ enabled: Bool) async {
        guard !changing, let service else { return }
        refresh()
        guard status != .notFound else { return }
        // A pending registration is not enabled, but can still be removed.
        guard enabled != isEnabled || (!enabled && requiresApproval) else { return }
        // A denied or pending registration already exists. Re-registering it
        // cannot grant consent; show the explicit System Settings action.
        if enabled && requiresApproval { return }
        changing = true
        errorMessage = nil
        defer { changing = false }
        do {
            if enabled { try service.register() }
            else { try await service.unregister() }
        } catch {
            errorMessage = L10n.tr("无法更新登录启动设置。\(error.localizedDescription)")
        }
        status = service.status
        if enabled && requiresApproval { errorMessage = nil }
    }

    func openSystemSettings() { service?.openSystemSettings() }
}
#endif
