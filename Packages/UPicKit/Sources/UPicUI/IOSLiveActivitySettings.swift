#if os(iOS)
import ActivityKit
import Foundation
import Observation

/// Mirrors the system ActivityKit authorization state for both Settings UI
/// and `UPicUploadActivityManager`, keeping iOS Settings as the single source
/// of truth instead of duplicating a conflicting in-app toggle.
@MainActor @Observable public final class IOSLiveActivitySettings {
    public static let shared = IOSLiveActivitySettings()

    public private(set) var systemActivitiesEnabled: Bool?

    @ObservationIgnored public var onSystemEnablementResolved: (@MainActor (Bool) -> Void)?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?

    public var areActivitiesEnabled: Bool {
        systemActivitiesEnabled ?? false
    }

    public init(monitorSystem: Bool = true) {
        if monitorSystem {
            startMonitoringSystemAuthorization()
        }
    }

    public func refreshSystemAuthorization() {
        Task.detached(priority: .userInitiated) { [weak self] in
            let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
            await MainActor.run { [weak self] in
                self?.applySystemAuthorization(enabled)
            }
        }
    }

    private func startMonitoringSystemAuthorization() {
        guard monitorTask == nil else { return }
        monitorTask = Task.detached(priority: .userInitiated) { [weak self] in
            let info = ActivityAuthorizationInfo()
            let initial = info.areActivitiesEnabled
            await MainActor.run { [weak self] in
                self?.applySystemAuthorization(initial)
            }
            for await enabled in info.activityEnablementUpdates {
                guard !Task.isCancelled else { break }
                await MainActor.run { [weak self] in
                    self?.applySystemAuthorization(enabled)
                }
            }
        }
    }

    func applySystemAuthorization(_ enabled: Bool) {
        let changed = systemActivitiesEnabled != enabled
        systemActivitiesEnabled = enabled
        if changed || enabled {
            onSystemEnablementResolved?(enabled)
        }
    }
}
#endif
