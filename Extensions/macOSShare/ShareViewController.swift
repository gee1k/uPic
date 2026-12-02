import AppKit
import SwiftUI
import UPicUI
import OSLog

final class ShareViewController: NSViewController {
    override func loadView() {
        do {
            let model = try AppModel(backgroundIdentifier: "com.svend.uPic.macos.uPicShareExtension.transfers", allowsCloudSync: false, executionScope: .newJobsOnly, entitlementSource: .sharedSnapshot)
            installCompletionHandoff(on: model)
            guard let context = extensionContext else { throw CocoaError(.coderInvalidValue) }
            let host = NSHostingView(rootView: ShareUploadView(model: model, context: context))
            install(host, size: NSSize(width: 460, height: 300))
        } catch {
            let host = NSHostingView(rootView: ShareStartupFailureView(error: error) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            })
            install(host, size: NSSize(width: 460, height: 260))
        }
    }

    /// Persist admission before AppModel refreshes its first upload snapshot.
    /// The host may start after a small upload has already finished; the receipt
    /// makes this a new completion, rather than indistinguishable old history.
    private func installCompletionHandoff(on model: AppModel) {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic") else { return }
        let inbox = ShareNotificationInbox(directory: group.appendingPathComponent("UploadNotifications", isDirectory: true))
        model.prepareContinuedUpload = { ids, generation in
            guard !ids.isEmpty else { return }
            let receipt = ShareNotificationReceipt(generation: generation, jobIDs: ids)
            do {
                try inbox.write(receipt)
                Self.wakeContainingApplication(receipt: receipt.id)
            } catch {
                Logger(subsystem: "com.svend.uPic.macos", category: "ShareNotifications")
                    .error("Unable to persist share completion admission: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Open the host embedded around this extension, never a different installed
    /// build resolved by bundle identifier. This URL carries only a receipt ID.
    private static func wakeContainingApplication(receipt: UUID) {
        let bundle = Bundle(for: ShareViewController.self)
        guard bundle.bundleIdentifier == "com.svend.uPic.macos.uPicShareExtension" else { return }
        let extensionURL = bundle.bundleURL.standardizedFileURL
        let plugIns = extensionURL.deletingLastPathComponent()
        let contents = plugIns.deletingLastPathComponent()
        let application = contents.deletingLastPathComponent()
        guard extensionURL.pathExtension == "appex", plugIns.lastPathComponent == "PlugIns",
              contents.lastPathComponent == "Contents", application.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.arguments = ["--background-upload"]
        NSWorkspace.shared.open([ShareNotificationInbox.wakeURL(for: receipt)],
                                withApplicationAt: application, configuration: configuration) { _, error in
            if let error {
                Logger(subsystem: "com.svend.uPic.macos", category: "ShareNotifications")
                    .error("Unable to wake upload notification host: \((error as NSError).code, privacy: .public)")
            }
        }
    }

    /// The system owns the share window. Advertise a compact preferred size,
    /// then let its container resize the SwiftUI surface without imposing the
    /// form's intrinsic content height on the host window.
    private func install<Content: View>(_ host: NSHostingView<Content>, size: NSSize) {
        preferredContentSize = size
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        view = container
    }
}
