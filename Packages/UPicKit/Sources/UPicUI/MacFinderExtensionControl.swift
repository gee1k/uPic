import UPicLocalization
#if os(macOS)
import SwiftUI
import FinderSync
import AppKit

/// The system owns consent. Refresh the actual extension state on return from
/// System Settings instead of storing a switch that could falsely claim enablement.
struct MacFinderExtensionControl: View {
    @State private var isEnabled = FIFinderSyncController.isExtensionEnabled

    var body: some View {
        HStack(spacing: 12) {
            Text(isEnabled ? L10n.tr("已启用") : L10n.tr("未启用"))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.finderExtensionStatus")
            Button(L10n.tr("管理扩展…")) { FIFinderSyncController.showExtensionManagementInterface() }
                .controlSize(.small)
                .accessibilityIdentifier("settings.manageFinderExtension")
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() { isEnabled = FIFinderSyncController.isExtensionEnabled }
}
#endif
