import UIKit
import SwiftUI
import UPicUI

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        do {
            let model = try AppModel(backgroundIdentifier: "com.svend.uPic.ios.share.transfers", allowsCloudSync: false, executionScope: .newJobsOnly, entitlementSource: .sharedSnapshot)
            guard let context = extensionContext else { throw CocoaError(.coderInvalidValue) }
            let host = UIHostingController(rootView: IOSShareWidgetSyncWrapper(model: model, context: context) { [weak self] active in
                self?.isModalInPresentation = active
            })
            addChild(host); host.view.frame = view.bounds; host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view); host.didMove(toParent: self)
        } catch {
            let host = UIHostingController(rootView: ShareStartupFailureView(error: error) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            })
            addChild(host); host.view.frame = view.bounds; host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view); host.didMove(toParent: self)
        }
    }
}

private struct IOSShareWidgetSyncWrapper: View {
    let model: AppModel
    let context: NSExtensionContext
    let onActivityChange: (Bool) -> Void

    var body: some View {
        ShareUploadView(model: model, context: context, onActivityChange: onActivityChange)
            .onChange(of: model.records) { _, _ in
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
            }
            .onDisappear {
                UPicWidgetSnapshotPublisher.shared.publish(from: model, force: false)
            }
    }
}
