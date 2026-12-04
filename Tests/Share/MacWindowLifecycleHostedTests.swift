#if os(macOS)
import AppKit
import CoreServices
import XCTest
import UPicUI
@testable import uPic

/// Tests real AppKit windows and the production delegate inside the isolated
/// app host. No UI automation permission, uploads, or purchases are involved.
final class MacWindowLifecycleHostedTests: XCTestCase {
    @MainActor func testCloseAndReopenPreserveWindowContentAndDockPolicy() async throws {
        try requireIsolatedHost()
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool, true)
        let originalPolicy = NSApp.activationPolicy()
        let delegate = MacAppDelegate()
        let window = makeWindow()
        defer { window.close(); NSApp.setActivationPolicy(originalPolicy) }
        let draft = NSTextField(string: "Unsaved synthetic target")
        window.contentView = draft
        delegate.registerMainWindow(window)

        // Reopening a SwiftUI-retained window must not discard its content or
        // lose close observers after the first trip through accessory mode.
        for _ in 0..<2 {
            delegate.showMainWindow()
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(NSApp.activationPolicy(), .regular)
            window.close()
            XCTAssertFalse(window.isVisible)
            try await waitUntil { NSApp.activationPolicy() == .accessory }
            XCTAssertEqual(NSApp.activationPolicy(), .accessory)
            XCTAssertTrue(delegate.mainWindow === window)
            XCTAssertTrue(window.contentView === draft)
            XCTAssertEqual(draft.stringValue, "Unsaved synthetic target")
        }
        delegate.showMainWindow()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
    }

    @MainActor func testMinimizeAndHideKeepDockAndReopenRestoresWindow() async throws {
        try requireIsolatedHost()
        let originalPolicy = NSApp.activationPolicy()
        let delegate = MacAppDelegate()
        let window = makeWindow()
        defer { NSApp.unhide(nil); window.close(); NSApp.setActivationPolicy(originalPolicy) }
        delegate.registerMainWindow(window)
        delegate.showMainWindow()
        window.miniaturize(nil)
        try await waitUntil { window.isMiniaturized }
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        delegate.showMainWindow()
        try await waitUntil { !window.isMiniaturized && window.isVisible }
        NSApp.hide(nil)
        try await waitUntil { NSApp.isHidden }
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        delegate.showMainWindow()
        try await waitUntil { !NSApp.isHidden && window.isVisible }
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
    }

    @MainActor func testOnlyRegisteredPrimaryWindowControlsDock() throws {
        try requireIsolatedHost()
        let originalPolicy = NSApp.activationPolicy()
        let delegate = MacAppDelegate()
        let previous = makeWindow()
        let main = makeWindow()
        let secondary = makeWindow()
        defer {
            previous.close(); secondary.close(); main.close()
            NSApp.setActivationPolicy(originalPolicy)
        }
        delegate.registerMainWindow(previous)
        delegate.registerMainWindow(main)
        delegate.showMainWindow()
        previous.close()
        secondary.makeKeyAndOrderFront(nil)
        secondary.close()
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        XCTAssertTrue(main.isVisible)
        main.close()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        delegate.showMainWindow()
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        main.close()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
    }

    func testReopenPolicySuppressesBackgroundShortcutAndReceiptWakes() {
        let backgroundReopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        XCTAssertFalse(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: false,
                hasPendingShareNotification: false,
                isApplicationActive: false,
                reopenAppleEvent: backgroundReopen
            )
        )

        let explicitNoActivation = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        explicitNoActivation.setParam(
            NSAppleEventDescriptor(boolean: false),
            forKeyword: AEKeyword(kAEApplicationActivationExpected)
        )
        XCTAssertFalse(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: false,
                hasPendingShareNotification: false,
                isApplicationActive: true,
                reopenAppleEvent: explicitNoActivation
            )
        )

        let foregroundReopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        foregroundReopen.setParam(
            NSAppleEventDescriptor(boolean: true),
            forKeyword: AEKeyword(kAEApplicationActivationExpected)
        )
        XCTAssertTrue(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: false,
                hasPendingShareNotification: false,
                isApplicationActive: false,
                reopenAppleEvent: foregroundReopen
            )
        )
        XCTAssertFalse(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: true,
                hasPendingShareNotification: false,
                isApplicationActive: true,
                reopenAppleEvent: foregroundReopen
            )
        )
        XCTAssertFalse(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: false,
                hasPendingShareNotification: true,
                isApplicationActive: true,
                reopenAppleEvent: foregroundReopen
            )
        )
        XCTAssertTrue(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: false,
                hasPendingShareNotification: false,
                isApplicationActive: true,
                reopenAppleEvent: backgroundReopen
            )
        )
        XCTAssertTrue(
            MacReopenPolicy.shouldShowMainWindow(
                hasPendingFinderReceipt: false,
                hasPendingShareNotification: false,
                isApplicationActive: false,
                reopenAppleEvent: nil
            )
        )
    }

    @MainActor private func requireIsolatedHost() throws {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard environment["UPIC_TEST_STORAGE_NAME"] == "uPic-Share-Host",
              environment["UPIC_TEST_DATA_DIR"] == nil,
              let model = AppEnvironment.model,
              model.store.directory.standardizedFileURL == FileManager.default.temporaryDirectory
                .appendingPathComponent("uPic-Share-Host", isDirectory: true).standardizedFileURL,
              model.vault.service.hasPrefix("com.svend.uPic.next.testing.") else {
            throw WindowFixtureFailure("Refusing window tests outside the isolated DEBUG share host")
        }
        #else
        throw WindowFixtureFailure("Window tests require a DEBUG app host")
        #endif
    }

    @MainActor private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @MainActor private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw WindowFixtureFailure("AppKit did not complete the window transition")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private struct WindowFixtureFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
