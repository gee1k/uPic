#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import UPicUI

@Suite(.serialized) @MainActor
struct CredentialInputSessionTests {
    @Test func finishingClearsAttachedAndDetachedNativeBuffersWithoutPublishingAnEdit() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousKeyWindow?.makeKey() }

        let session = CredentialInputSession()
        let originals = ["synthetic-access", "synthetic-e\u{301}-secret", "synthetic-session-token"]
        let fields = originals.enumerated().map { index, value in
            let field = UITextField(frame: CGRect(x: 16, y: 60 + index * 50, width: 280, height: 40))
            field.isSecureTextEntry = true
            field.text = value
            host.view.addSubview(field)
            session.register(field)
            return field
        }
        let bindings = originals.map(CredentialBindingSpy.init)
        for (field, binding) in zip(fields, bindings) {
            field.addTarget(binding, action: #selector(CredentialBindingSpy.editingChanged(_:)), for: .editingChanged)
            // Establish that each real target/action connection works before
            // measuring whether session cleanup publishes an unwanted edit.
            field.sendActions(for: .editingChanged)
            #expect(binding.writeCount == 1)
        }

        #expect(fields[1].becomeFirstResponder())
        #expect(fields[1].isFirstResponder)
        fields[2].removeFromSuperview()
        #expect(fields[2].superview == nil)
        #expect(!session.isFinished)
        session.finish()

        #expect(session.isFinished)
        for (index, field) in fields.enumerated() {
            #expect(field.text == "")
            #expect(field.isSecureTextEntry)
            #expect(!field.isFirstResponder)
            #expect(bindings[index].writeCount == 1)
            #expect(Data(bindings[index].value.utf8) == Data(originals[index].utf8))
        }
    }

    @Test func finishedSessionClearsLateFieldsIsIdempotentAndNeverRetainsEditors() {
        let session = CredentialInputSession()
        weak var releasedBeforeFinish: UITextField?
        autoreleasepool {
            let field = UITextField()
            field.isSecureTextEntry = true
            field.text = "synthetic-transient"
            releasedBeforeFinish = field
            session.register(field)
        }
        #expect(releasedBeforeFinish == nil)
        session.finish()
        #expect(session.isFinished)

        let original = "synthetic-e\u{301}-late-token"
        let binding = CredentialBindingSpy(original)
        weak var releasedAfterFinish: UITextField?
        autoreleasepool {
            let late = UITextField()
            late.isSecureTextEntry = true
            late.text = original
            late.addTarget(binding, action: #selector(CredentialBindingSpy.editingChanged(_:)), for: .editingChanged)
            releasedAfterFinish = late

            session.register(late)
            #expect(late.text == "")
            #expect(late.isSecureTextEntry)
            #expect(session.isFinished)
            session.finish()
            session.finish()
            // A repeated registration during dismissal must not revive either
            // the native buffer or the session's permission to refill editors.
            session.register(late)
            #expect(late.text == "")
            #expect(late.isSecureTextEntry)
            #expect(session.isFinished)
            #expect(binding.writeCount == 0)
            #expect(Data(binding.value.utf8) == Data(original.utf8))
        }
        #expect(releasedAfterFinish == nil)
        session.finish()
        #expect(session.isFinished)
        #expect(binding.writeCount == 0)
    }
}

@MainActor private final class CredentialBindingSpy: NSObject {
    private(set) var value: String
    private(set) var writeCount = 0
    init(_ value: String) { self.value = value }

    @objc func editingChanged(_ field: UITextField) {
        value = field.text ?? ""
        writeCount += 1
    }
}
#endif
