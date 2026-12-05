import UPicLocalization
#if os(macOS)
import SwiftUI
import FinderSync
import AppKit

/// The system owns consent. Refresh the actual extension state on return from
/// System Settings instead of storing a switch that could falsely claim enablement.
struct MacFinderExtensionControl: View {
    @State private var isEnabled = FIFinderSyncController.isExtensionEnabled
    @State private var isVisible = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isEnabled ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(isEnabled ? L10n.tr("已启用") : L10n.tr("未启用"))
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                    .fixedSize()
                    .accessibilityIdentifier("settings.finderExtensionStatus")
            }
            Button(L10n.tr("管理扩展…")) { FIFinderSyncController.showExtensionManagementInterface() }
                .controlSize(.small)
                .fixedSize()
                .accessibilityIdentifier("settings.manageFinderExtension")
        }
        .onAppear {
            isVisible = true
            refresh()
        }
        .onDisappear { isVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard isVisible else { return }
            refresh()
        }
    }

    private func refresh() {
        let enabled = FIFinderSyncController.isExtensionEnabled
        if isEnabled != enabled {
            isEnabled = enabled
        }
    }
}
#endif
