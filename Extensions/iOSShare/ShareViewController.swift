import UIKit
import SwiftUI
import UPicUI

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        do {
            let model = try AppModel(backgroundIdentifier: "com.svend.uPic.ios.share.transfers", allowsCloudSync: false, executionScope: .newJobsOnly, entitlementSource: .sharedSnapshot)
            guard let context = extensionContext else { throw CocoaError(.coderInvalidValue) }
            let host = UIHostingController(rootView: ShareUploadView(model: model, context: context))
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
