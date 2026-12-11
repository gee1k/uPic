#if os(iOS)
import UIKit

/// Owns only the temporary native editors of one configuration sheet. API
/// tokens already live in the draft/store; UIKit must not mistake removal of
/// populated secure inputs for completion of a username/password login.
@MainActor final class CredentialInputSession {
    private let fields = NSHashTable<UITextField>.weakObjects()
    private(set) var isFinished = false

    func register(_ field: UITextField) {
        fields.add(field)
        if isFinished { field.text = "" }
    }

    func focus(identifier: String) {
        guard !isFinished else { return }
        for field in fields.allObjects where field.accessibilityIdentifier == identifier {
            if !field.isFirstResponder {
                field.becomeFirstResponder()
            }
            return
        }
    }

    /// Clear native buffers before removing the sheet. Setting UITextField.text
    /// does not send editingChanged, so it never overwrites the saved model or
    /// SwiftUI draft. Keep secure entry enabled throughout dismissal.
    func finish() {
        isFinished = true
        for field in fields.allObjects {
            field.text = ""
            field.resignFirstResponder()
        }
        fields.removeAllObjects()
    }
}
#endif
